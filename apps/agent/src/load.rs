//! Real HTTP load for the load generator participant (#26): for the load
//! phase, `concurrency` workers each keep one HTTP/1.1 keep-alive connection to
//! the target and send requests from a weighted mix (method, path, headers,
//! optional JSON body). It is a closed loop: each worker sends its next request
//! when the previous response has been read. Responses are read exactly
//! (Content-Length or chunked), so connections are reused and the generator
//! does not exhaust local ports. Std-only, like the rest of the agent; no TLS.
//!
//! The mix comes from the manifest's http_load 1.1.0 workload via the control
//! plane's load spec (`LoadSpec::parse`), or from CLI flags (`HttpLoad::from_url`,
//! GET only). The result is a summary for the run record: request counts, HTTP
//! and transport errors, throughput, and latency percentiles, overall and per
//! request.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::time::{Duration, Instant};

use crate::json::Json;

/// One request in the mix.
#[derive(Clone, Debug, PartialEq)]
pub struct HttpRequest {
    pub name: String,
    pub method: String,
    /// Absolute path on the target, e.g. `/petclinic/api/owners`.
    pub path: String,
    pub headers: Vec<(String, String)>,
    /// JSON body bytes, sent as application/json.
    pub body: Option<String>,
    pub weight: u32,
}

impl HttpRequest {
    pub fn get(path: &str) -> Self {
        HttpRequest {
            name: format!("GET {path}"),
            method: "GET".to_string(),
            path: path.to_string(),
            headers: Vec::new(),
            body: None,
            weight: 1,
        }
    }
}

/// What to send during the load phase.
#[derive(Clone, Debug)]
pub struct HttpLoad {
    pub host: String,
    pub port: u16,
    pub requests: Vec<HttpRequest>,
    /// Workers, each with its own connection: in a closed loop the number of
    /// concurrent senders; at a fixed rate the most requests in flight.
    pub concurrency: usize,
    /// Per-request I/O timeout.
    pub timeout: Duration,
    /// Fixed total request rate (open loop), or None for a closed loop.
    pub rate_rps: Option<f64>,
}

/// A request sent this much after its scheduled time counts as late: the
/// workers could not keep the fixed rate (the service or `concurrency` limits).
const LATE_AFTER: Duration = Duration::from_millis(10);

impl HttpLoad {
    /// Parses `http://host[:port]/base` plus GET `paths` relative to it (CLI use).
    pub fn from_url(url: &str, paths: &[String], concurrency: usize) -> Result<Self, String> {
        let rest = url
            .strip_prefix("http://")
            .ok_or_else(|| format!("only http:// URLs are supported: {url}"))?;
        let (authority, base) = match rest.find('/') {
            Some(i) => (&rest[..i], rest[i..].trim_end_matches('/')),
            None => (rest, ""),
        };
        let (host, port) = match authority.rsplit_once(':') {
            Some((h, p)) => (
                h.to_string(),
                p.parse().map_err(|_| format!("bad port in {url}"))?,
            ),
            None => (authority.to_string(), 80),
        };
        let requests: Vec<HttpRequest> = if paths.is_empty() {
            vec![HttpRequest::get(if base.is_empty() { "/" } else { base })]
        } else {
            paths
                .iter()
                .map(|p| HttpRequest::get(&format!("{base}/{}", p.trim_start_matches('/'))))
                .collect()
        };
        Ok(HttpLoad {
            host,
            port,
            requests,
            concurrency: concurrency.max(1),
            timeout: Duration::from_secs(10),
            rate_rps: None,
        })
    }

    /// The paths in the mix (for display).
    pub fn paths(&self) -> Vec<String> {
        self.requests.iter().map(|r| r.path.clone()).collect()
    }

    /// The weighted schedule: request indices, each repeated by its weight.
    fn schedule(&self) -> Vec<usize> {
        self.requests
            .iter()
            .enumerate()
            .flat_map(|(i, r)| std::iter::repeat(i).take(r.weight.max(1) as usize))
            .collect()
    }
}

/// The load generator's instructions for one attempt, from the control plane.
#[derive(Clone, Debug)]
pub struct LoadSpec {
    /// "load" sends the mix; "idle" (a baseline run) sends nothing.
    pub idle: bool,
    pub warmup: Duration,
    pub duration: Duration,
    pub http: HttpLoad,
}

impl LoadSpec {
    pub fn parse(text: &str) -> Result<Self, String> {
        let doc = Json::parse(text)?;
        let num = |key: &str| {
            doc.get(key)
                .and_then(Json::as_f64)
                .ok_or(format!("load spec: missing {key}"))
        };
        let target = doc.get("target").ok_or("load spec: missing target")?;
        let requests = doc
            .get("requests")
            .and_then(Json::as_array)
            .ok_or("load spec: missing requests")?
            .iter()
            .map(|r| {
                let text = |key: &str| r.get(key).and_then(Json::as_str).map(str::to_string);
                let headers = r
                    .get("headers")
                    .and_then(Json::as_array)
                    .unwrap_or(&[])
                    .iter()
                    .filter_map(|pair| {
                        let pair = pair.as_array()?;
                        Some((
                            pair.first()?.as_str()?.to_string(),
                            pair.get(1)?.as_str()?.to_string(),
                        ))
                    })
                    .filter(|(k, v)| !k.contains(['\r', '\n', ':']) && !v.contains(['\r', '\n']))
                    .collect();
                Ok(HttpRequest {
                    name: text("name").unwrap_or_default(),
                    method: text("method").unwrap_or_else(|| "GET".to_string()),
                    path: text("path").ok_or("load spec: request without path")?,
                    headers,
                    body: r
                        .get("body")
                        .filter(|b| !b.is_null())
                        .and_then(Json::as_str)
                        .map(str::to_string),
                    weight: r
                        .get("weight")
                        .and_then(Json::as_f64)
                        .unwrap_or(1.0)
                        .max(1.0) as u32,
                })
            })
            .collect::<Result<Vec<_>, String>>()?;
        if requests.is_empty() {
            return Err("load spec: no requests".to_string());
        }
        if requests.iter().any(|r| {
            r.path.contains(['\r', '\n', ' ']) || !r.method.chars().all(|c| c.is_ascii_uppercase())
        }) {
            return Err("load spec: invalid request line".to_string());
        }
        Ok(LoadSpec {
            idle: doc.get("mode").and_then(Json::as_str) == Some("idle"),
            warmup: Duration::from_secs_f64(num("warmup_s")?.max(0.0)),
            duration: Duration::from_secs_f64(num("duration_s")?.max(0.0)),
            http: HttpLoad {
                host: target
                    .get("host")
                    .and_then(Json::as_str)
                    .ok_or("load spec: missing target.host")?
                    .to_string(),
                port: target.get("port").and_then(Json::as_f64).unwrap_or(80.0) as u16,
                requests,
                concurrency: num("concurrency")?.max(1.0) as usize,
                rate_rps: doc
                    .get("rate_rps")
                    .and_then(Json::as_f64)
                    .filter(|r| *r > 0.0),
                timeout: Duration::from_secs_f64(
                    doc.get("timeout_s")
                        .and_then(Json::as_f64)
                        .unwrap_or(10.0)
                        .max(0.1),
                ),
            },
        })
    }
}

/// Counts for one request of the mix (or the whole load).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Counts {
    pub requests: u64,
    pub ok: u64,                // 2xx
    pub http_errors: u64,       // non-2xx responses
    pub transport_errors: u64,  // connect/read/write failures and timeouts
    pub latencies_ms: Vec<f64>, // of completed responses
    pub late: u64,              // fixed rate: sent more than LATE_AFTER behind schedule
}

impl Counts {
    fn merge(&mut self, other: &Counts) {
        self.requests += other.requests;
        self.ok += other.ok;
        self.http_errors += other.http_errors;
        self.transport_errors += other.transport_errors;
        self.latencies_ms.extend_from_slice(&other.latencies_ms);
        self.late += other.late;
    }

    /// Latency percentile (nearest rank) in ms, or None without responses.
    pub fn percentile(&self, p: f64) -> Option<f64> {
        if self.latencies_ms.is_empty() {
            return None;
        }
        let mut sorted = self.latencies_ms.clone();
        sorted.sort_by(|a, b| a.partial_cmp(b).unwrap());
        let rank = ((p / 100.0) * sorted.len() as f64).ceil() as usize;
        Some(sorted[rank.clamp(1, sorted.len()) - 1])
    }

    fn latency_json(&self) -> String {
        let ms = |v: Option<f64>| v.map_or("null".to_string(), |x| format!("{x:.3}"));
        format!(
            "{{\"p50\":{},\"p95\":{},\"p99\":{},\"max\":{}}}",
            ms(self.percentile(50.0)),
            ms(self.percentile(95.0)),
            ms(self.percentile(99.0)),
            ms(self.latencies_ms.iter().cloned().reduce(f64::max)),
        )
    }
}

/// What the load phase did: totals and per request of the mix.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct LoadStats {
    pub total: Counts,
    pub per_request: Vec<Counts>,
    pub duration_s: f64,
}

impl LoadStats {
    pub fn rps(&self) -> f64 {
        if self.duration_s > 0.0 {
            self.total.requests as f64 / self.duration_s
        } else {
            0.0
        }
    }

    /// The summary reported with the load generator's `complete`.
    pub fn to_json(&self, load: &HttpLoad) -> String {
        let esc = |s: &str| s.replace('\\', "\\\\").replace('"', "\\\"");
        let paths: Vec<String> = load
            .paths()
            .iter()
            .map(|p| format!("\"{}\"", esc(p)))
            .collect();
        let per: Vec<String> = load
            .requests
            .iter()
            .zip(&self.per_request)
            .map(|(r, c)| {
                format!(
                    "{{\"name\":\"{}\",\"method\":\"{}\",\"path\":\"{}\",\"weight\":{},\"requests\":{},\"ok\":{},\
                     \"http_errors\":{},\"transport_errors\":{},\"late\":{},\"latency_ms\":{}}}",
                    esc(&r.name), r.method, esc(&r.path), r.weight, c.requests, c.ok, c.http_errors,
                    c.transport_errors, c.late, c.latency_json()
                )
            })
            .collect();
        let t = &self.total;
        let rate = load
            .rate_rps
            .map_or("null".to_string(), |r| format!("{r:.2}"));
        format!(
            "{{\"kind\":\"http_load\",\"target\":\"{}:{}\",\"paths\":[{}],\"concurrency\":{},\
             \"mode\":\"{}\",\"rate_rps\":{},\"late\":{},\
             \"requests\":{},\"ok\":{},\"http_errors\":{},\"transport_errors\":{},\
             \"duration_s\":{:.3},\"rps\":{:.2},\"latency_ms\":{},\"per_request\":[{}]}}",
            load.host,
            load.port,
            paths.join(","),
            load.concurrency,
            if load.rate_rps.is_some() {
                "fixed_rate"
            } else {
                "closed_loop"
            },
            rate,
            t.late,
            t.requests,
            t.ok,
            t.http_errors,
            t.transport_errors,
            self.duration_s,
            self.rps(),
            t.latency_json(),
            per.join(",")
        )
    }
}

/// Runs the load for `duration` and returns what it did.
pub fn run_http_load(load: &HttpLoad, duration: Duration) -> LoadStats {
    let started = Instant::now();
    let deadline = started + duration;
    let schedule = load.schedule();
    let mut stats = LoadStats {
        per_request: vec![Counts::default(); load.requests.len()],
        ..LoadStats::default()
    };
    std::thread::scope(|scope| {
        let workers: Vec<_> = (0..load.concurrency)
            .map(|worker| {
                let schedule = &schedule;
                scope.spawn(move || worker_loop(load, schedule, worker, started, deadline))
            })
            .collect();
        for w in workers {
            if let Ok(per) = w.join() {
                for (i, counts) in per.iter().enumerate() {
                    stats.per_request[i].merge(counts);
                    stats.total.merge(counts);
                }
            }
        }
    });
    stats.duration_s = started.elapsed().as_secs_f64();
    stats
}

fn worker_loop(
    load: &HttpLoad,
    schedule: &[usize],
    worker: usize,
    started: Instant,
    deadline: Instant,
) -> Vec<Counts> {
    let mut per = vec![Counts::default(); load.requests.len()];
    let mut conn: Option<Connection> = None;
    let workers = load.concurrency.max(1);
    // Closed loop: stagger each worker's starting point in the schedule.
    // Fixed rate: worker w takes global slots w, w + n, w + 2n, ... of one
    // schedule at rate_rps, so the mix and the total rate are exact.
    let mut i = worker * schedule.len() / workers;
    let mut slot = worker as u64;
    loop {
        let scheduled = match load.rate_rps {
            Some(rate) => {
                let at = started + Duration::from_secs_f64(slot as f64 / rate);
                if at >= deadline {
                    break;
                }
                let now = Instant::now();
                if at > now {
                    std::thread::sleep(at - now);
                }
                Some(at)
            }
            None if Instant::now() >= deadline => break,
            None => None,
        };
        let index = match load.rate_rps {
            Some(_) => schedule[(slot as usize) % schedule.len()],
            None => schedule[i % schedule.len()],
        };
        i += 1;
        slot += workers as u64;
        let request = &load.requests[index];
        let counts = &mut per[index];
        counts.requests += 1;
        if conn.is_none() {
            match Connection::open(load) {
                Ok(c) => conn = Some(c),
                Err(_) => {
                    counts.transport_errors += 1;
                    std::thread::sleep(Duration::from_millis(50)); // don't spin on a down target
                    continue;
                }
            }
        }
        let sent = Instant::now();
        // At a fixed rate, latency counts from the scheduled time, so time spent
        // waiting behind a slow response is not hidden (coordinated omission).
        let from = scheduled.unwrap_or(sent);
        if scheduled.is_some_and(|at| sent.duration_since(at) > LATE_AFTER) {
            counts.late += 1;
        }
        match conn.as_mut().unwrap().send(&load.host, request) {
            Ok((status, keep_alive)) => {
                counts
                    .latencies_ms
                    .push(from.elapsed().as_secs_f64() * 1000.0);
                if (200..300).contains(&status) {
                    counts.ok += 1;
                } else {
                    counts.http_errors += 1;
                }
                if !keep_alive {
                    conn = None;
                }
            }
            Err(_) => {
                counts.transport_errors += 1;
                conn = None;
            }
        }
    }
    per
}

struct Connection {
    reader: BufReader<TcpStream>,
    writer: TcpStream,
}

impl Connection {
    fn open(load: &HttpLoad) -> std::io::Result<Self> {
        let stream = TcpStream::connect((load.host.as_str(), load.port))?;
        stream.set_read_timeout(Some(load.timeout))?;
        stream.set_write_timeout(Some(load.timeout))?;
        stream.set_nodelay(true)?;
        Ok(Connection {
            reader: BufReader::new(stream.try_clone()?),
            writer: stream,
        })
    }

    /// Sends one request and reads the full response. Returns (status, keep_alive).
    fn send(&mut self, host: &str, request: &HttpRequest) -> std::io::Result<(u16, bool)> {
        let mut head = format!(
            "{} {} HTTP/1.1\r\nHost: {host}\r\nUser-Agent: vf-agent-load\r\nConnection: keep-alive\r\n",
            request.method, request.path
        );
        let has = |name: &str| {
            request
                .headers
                .iter()
                .any(|(k, _)| k.eq_ignore_ascii_case(name))
        };
        if !has("accept") {
            head.push_str("Accept: application/json\r\n");
        }
        for (name, value) in &request.headers {
            head.push_str(&format!("{name}: {value}\r\n"));
        }
        if let Some(body) = &request.body {
            if !has("content-type") {
                head.push_str("Content-Type: application/json\r\n");
            }
            head.push_str(&format!("Content-Length: {}\r\n", body.len()));
        } else if request.method != "GET" && request.method != "DELETE" {
            head.push_str("Content-Length: 0\r\n");
        }
        head.push_str("\r\n");
        self.writer.write_all(head.as_bytes())?;
        if let Some(body) = &request.body {
            self.writer.write_all(body.as_bytes())?;
        }
        read_response(&mut self.reader)
    }
}

fn invalid(msg: &str) -> std::io::Error {
    std::io::Error::new(std::io::ErrorKind::InvalidData, msg.to_string())
}

/// Reads one HTTP/1.1 response (status line, headers, body) from the stream.
pub(crate) fn read_response<R: BufRead>(reader: &mut R) -> std::io::Result<(u16, bool)> {
    let mut line = String::new();
    if reader.read_line(&mut line)? == 0 {
        return Err(invalid("connection closed"));
    }
    let status: u16 = line
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .ok_or_else(|| invalid("bad status line"))?;
    let http10 = line.starts_with("HTTP/1.0");

    let mut content_length: Option<usize> = None;
    let mut chunked = false;
    let mut close = http10;
    loop {
        line.clear();
        if reader.read_line(&mut line)? == 0 {
            return Err(invalid("eof in headers"));
        }
        let header = line.trim_end();
        if header.is_empty() {
            break;
        }
        if let Some((name, value)) = header.split_once(':') {
            let value = value.trim();
            match name.to_ascii_lowercase().as_str() {
                "content-length" => content_length = value.parse().ok(),
                "transfer-encoding" => chunked = value.to_ascii_lowercase().contains("chunked"),
                "connection" => close = value.eq_ignore_ascii_case("close"),
                _ => {}
            }
        }
    }

    if status == 204 || status == 304 || (100..200).contains(&status) {
        return Ok((status, !close));
    }
    if chunked {
        loop {
            line.clear();
            reader.read_line(&mut line)?;
            let size = usize::from_str_radix(line.trim().split(';').next().unwrap_or(""), 16)
                .map_err(|_| invalid("bad chunk size"))?;
            if size == 0 {
                // Trailers until the empty line.
                loop {
                    line.clear();
                    if reader.read_line(&mut line)? == 0 || line.trim_end().is_empty() {
                        break;
                    }
                }
                break;
            }
            skip(reader, size + 2)?; // chunk data + CRLF
        }
        Ok((status, !close))
    } else if let Some(length) = content_length {
        skip(reader, length)?;
        Ok((status, !close))
    } else {
        // No framing: the body runs to EOF, so the connection cannot be reused.
        std::io::copy(reader, &mut std::io::sink())?;
        Ok((status, false))
    }
}

fn skip<R: Read>(reader: &mut R, n: usize) -> std::io::Result<()> {
    let copied = std::io::copy(&mut reader.take(n as u64), &mut std::io::sink())?;
    if copied as usize == n {
        Ok(())
    } else {
        Err(invalid("short body"))
    }
}
