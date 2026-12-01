//! Real HTTP load for the load generator participant (#26, first slice): for
//! the load phase, `concurrency` workers each keep one HTTP/1.1 keep-alive
//! connection to the target and send GET requests round-robin over `paths`
//! (a closed-loop load: each worker sends its next request when the previous
//! response has been read). Responses are read exactly (Content-Length or
//! chunked), so connections are reused and the generator does not exhaust
//! local ports. Std-only, like the rest of the agent; no TLS.
//!
//! The result is a summary for the run record: request counts, HTTP and
//! transport errors, throughput, and latency percentiles.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::time::{Duration, Instant};

/// What to send during the load phase.
#[derive(Clone, Debug)]
pub struct HttpLoad {
    pub host: String,
    pub port: u16,
    /// Request paths, e.g. `/petclinic/api/owners`; sent round-robin.
    pub paths: Vec<String>,
    /// Concurrent closed-loop workers, each with its own connection.
    pub concurrency: usize,
    /// Per-request I/O timeout.
    pub timeout: Duration,
}

impl HttpLoad {
    /// Parses `http://host[:port]/base` plus `paths` relative to it.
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
        let paths: Vec<String> = if paths.is_empty() {
            vec![if base.is_empty() {
                "/".to_string()
            } else {
                base.to_string()
            }]
        } else {
            paths
                .iter()
                .map(|p| format!("{base}/{}", p.trim_start_matches('/')))
                .collect()
        };
        Ok(HttpLoad {
            host,
            port,
            paths,
            concurrency: concurrency.max(1),
            timeout: Duration::from_secs(10),
        })
    }
}

/// What the load phase did.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct LoadStats {
    pub requests: u64,
    pub ok: u64,               // 2xx
    pub http_errors: u64,      // non-2xx responses
    pub transport_errors: u64, // connect/read/write failures and timeouts
    pub duration_s: f64,
    pub latencies_ms: Vec<f64>, // of completed responses
}

impl LoadStats {
    fn merge(&mut self, other: LoadStats) {
        self.requests += other.requests;
        self.ok += other.ok;
        self.http_errors += other.http_errors;
        self.transport_errors += other.transport_errors;
        self.latencies_ms.extend(other.latencies_ms);
    }

    pub fn rps(&self) -> f64 {
        if self.duration_s > 0.0 {
            self.requests as f64 / self.duration_s
        } else {
            0.0
        }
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

    /// The summary reported with the load generator's `complete`.
    pub fn to_json(&self, load: &HttpLoad) -> String {
        let ms = |v: Option<f64>| v.map_or("null".to_string(), |x| format!("{x:.3}"));
        let paths: Vec<String> = load
            .paths
            .iter()
            .map(|p| format!("\"{}\"", p.replace('\\', "\\\\").replace('"', "\\\"")))
            .collect();
        format!(
            "{{\"kind\":\"http_load\",\"target\":\"{}:{}\",\"paths\":[{}],\"concurrency\":{},\
             \"requests\":{},\"ok\":{},\"http_errors\":{},\"transport_errors\":{},\
             \"duration_s\":{:.3},\"rps\":{:.2},\
             \"latency_ms\":{{\"p50\":{},\"p95\":{},\"p99\":{},\"max\":{}}}}}",
            load.host,
            load.port,
            paths.join(","),
            load.concurrency,
            self.requests,
            self.ok,
            self.http_errors,
            self.transport_errors,
            self.duration_s,
            self.rps(),
            ms(self.percentile(50.0)),
            ms(self.percentile(95.0)),
            ms(self.percentile(99.0)),
            ms(self.latencies_ms.iter().cloned().reduce(f64::max)),
        )
    }
}

/// Runs the load for `duration` and returns what it did.
pub fn run_http_load(load: &HttpLoad, duration: Duration) -> LoadStats {
    let started = Instant::now();
    let deadline = started + duration;
    let mut total = LoadStats::default();
    std::thread::scope(|scope| {
        let workers: Vec<_> = (0..load.concurrency)
            .map(|worker| scope.spawn(move || worker_loop(load, worker, deadline)))
            .collect();
        for w in workers {
            if let Ok(stats) = w.join() {
                total.merge(stats);
            }
        }
    });
    total.duration_s = started.elapsed().as_secs_f64();
    total
}

fn worker_loop(load: &HttpLoad, worker: usize, deadline: Instant) -> LoadStats {
    let mut stats = LoadStats::default();
    let mut conn: Option<Connection> = None;
    let mut i = worker; // stagger the starting path per worker
    while Instant::now() < deadline {
        let path = &load.paths[i % load.paths.len()];
        i += 1;
        if conn.is_none() {
            match Connection::open(load) {
                Ok(c) => conn = Some(c),
                Err(_) => {
                    stats.requests += 1;
                    stats.transport_errors += 1;
                    std::thread::sleep(Duration::from_millis(50)); // don't spin on a down target
                    continue;
                }
            }
        }
        let sent = Instant::now();
        stats.requests += 1;
        match conn.as_mut().unwrap().get(&load.host, path) {
            Ok((status, keep_alive)) => {
                stats
                    .latencies_ms
                    .push(sent.elapsed().as_secs_f64() * 1000.0);
                if (200..300).contains(&status) {
                    stats.ok += 1;
                } else {
                    stats.http_errors += 1;
                }
                if !keep_alive {
                    conn = None;
                }
            }
            Err(_) => {
                stats.transport_errors += 1;
                conn = None;
            }
        }
    }
    stats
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

    /// Sends one GET and reads the full response. Returns (status, keep_alive).
    fn get(&mut self, host: &str, path: &str) -> std::io::Result<(u16, bool)> {
        let request = format!(
            "GET {path} HTTP/1.1\r\nHost: {host}\r\nAccept: application/json\r\n\
             User-Agent: vf-agent-load\r\nConnection: keep-alive\r\n\r\n"
        );
        self.writer.write_all(request.as_bytes())?;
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
