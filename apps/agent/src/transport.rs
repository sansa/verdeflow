//! A minimal std-only HTTP/1.1 client for the control plane's agent endpoints:
//! attempt operations (`POST /api/agent/attempts/:id/events`), and for a
//! collector the measurement spec and measurement upload (#85). It presents the
//! agent's grant as a bearer token. Kept dependency-free so the
//! crate still builds offline; TLS/mTLS (#35), retries, and connection reuse are
//! out of scope here. The HTTP status carries the authorization decision.

use std::io::{Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::time::Duration;

pub struct ControlPlaneClient {
    host: String,
    port: u16,
}

/// Coordination metadata sent with a report (see ControlPlaneClient::report_with).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct EventMeta {
    pub source_utc: Option<String>,
    pub rtt_s: Option<f64>,
    pub command_id: Option<String>,
    /// A small JSON object recorded with the event (e.g. the load summary on
    /// the load generator's `complete`). Sent verbatim: it must be valid JSON.
    pub detail: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HttpResponse {
    pub status: u16,
    pub body: String,
}

impl HttpResponse {
    /// A 2xx means the operation was authorized and applied.
    pub fn authorized(&self) -> bool {
        (200..300).contains(&self.status)
    }

    /// A 409 means the grant's lease was fenced by a newer lease.
    pub fn fenced(&self) -> bool {
        self.status == 409
    }
}

impl ControlPlaneClient {
    pub fn new(host: &str, port: u16) -> Self {
        ControlPlaneClient {
            host: host.to_string(),
            port,
        }
    }

    pub fn report_event(
        &self,
        attempt_id: &str,
        machine_identity: &str,
        operation: &str,
        grant_secret: &str,
    ) -> std::io::Result<HttpResponse> {
        self.report_with(
            attempt_id,
            machine_identity,
            operation,
            grant_secret,
            &EventMeta::default(),
        )
    }

    /// Reports an operation with coordination metadata: the participant's own
    /// clock reading (`source_utc`), the round-trip time of its previous report
    /// (`rtt_s`, bounding its clock offset), and a stable `command_id` so a
    /// retried command is recognised as a duplicate.
    pub fn report_with(
        &self,
        attempt_id: &str,
        machine_identity: &str,
        operation: &str,
        grant_secret: &str,
        meta: &EventMeta,
    ) -> std::io::Result<HttpResponse> {
        let mut body = format!(
            "{{\"machine_identity\":\"{}\",\"operation\":\"{}\"",
            json_escape(machine_identity),
            json_escape(operation)
        );
        if let Some(source_utc) = &meta.source_utc {
            body.push_str(&format!(",\"source_utc\":\"{}\"", json_escape(source_utc)));
        }
        if let Some(rtt_s) = meta.rtt_s {
            body.push_str(&format!(",\"rtt_s\":{rtt_s:.6}"));
        }
        if let Some(command_id) = &meta.command_id {
            body.push_str(&format!(",\"command_id\":\"{}\"", json_escape(command_id)));
        }
        if let Some(detail) = &meta.detail {
            body.push_str(&format!(",\"detail\":{}", detail.trim()));
        }
        body.push('}');
        let path = format!("/api/agent/attempts/{}/events", attempt_id);
        self.send("POST", &path, grant_secret, Some(&body))
    }

    /// Fetches the collector's measurement spec (`GET
    /// /api/agent/attempts/:id/measurement_spec`). The body is the stdin
    /// document for the measure pipeline and is passed through unparsed.
    /// Fetches the load generator's load spec (`GET
    /// /api/agent/attempts/:id/load_spec`): the manifest's request mix, warm-up,
    /// window, and whether this run is an idle baseline.
    pub fn load_spec(
        &self,
        attempt_id: &str,
        machine_identity: &str,
        grant_secret: &str,
    ) -> std::io::Result<HttpResponse> {
        let path = format!(
            "/api/agent/attempts/{}/load_spec?machine_identity={}",
            attempt_id,
            percent_encode(machine_identity)
        );
        self.send("GET", &path, grant_secret, None)
    }

    pub fn measurement_spec(
        &self,
        attempt_id: &str,
        machine_identity: &str,
        grant_secret: &str,
    ) -> std::io::Result<HttpResponse> {
        let path = format!(
            "/api/agent/attempts/{}/measurement_spec?machine_identity={}",
            attempt_id,
            percent_encode(machine_identity)
        );
        self.send("GET", &path, grant_secret, None)
    }

    /// Uploads a measurement (`POST /api/agent/attempts/:id/measurements`).
    /// `measurement_json` is the measure pipeline's JSON output, embedded
    /// verbatim; the control plane seals and re-analyzes it.
    pub fn submit_measurement(
        &self,
        attempt_id: &str,
        machine_identity: &str,
        measurement_json: &str,
        grant_secret: &str,
    ) -> std::io::Result<HttpResponse> {
        let body = format!(
            "{{\"machine_identity\":\"{}\",\"measurement\":{}}}",
            json_escape(machine_identity),
            measurement_json.trim()
        );
        let path = format!("/api/agent/attempts/{}/measurements", attempt_id);
        self.send("POST", &path, grant_secret, Some(&body))
    }

    /// The device agent's heartbeat (`POST /api/agent/device/heartbeat`),
    /// authenticated by the host's device token. `body_json` is sent verbatim.
    /// Bounded by timeouts, so a lost connection cannot stall the daemon.
    pub fn device_heartbeat(&self, token: &str, body_json: &str) -> std::io::Result<HttpResponse> {
        self.send_with(
            "POST",
            "/api/agent/device/heartbeat",
            token,
            Some(body_json),
            Some(Duration::from_secs(20)),
        )
    }

    /// The device agent's report on a deployment
    /// (`POST /api/agent/device/deployments/:id`), with its device token.
    pub fn device_deployment_report(
        &self,
        token: &str,
        deployment_id: &str,
        body_json: &str,
    ) -> std::io::Result<HttpResponse> {
        let path = format!(
            "/api/agent/device/deployments/{}",
            percent_encode(deployment_id)
        );
        self.send_with(
            "POST",
            &path,
            token,
            Some(body_json),
            Some(Duration::from_secs(20)),
        )
    }

    fn send(
        &self,
        method: &str,
        path: &str,
        grant_secret: &str,
        body: Option<&str>,
    ) -> std::io::Result<HttpResponse> {
        self.send_with(method, path, grant_secret, body, None)
    }

    fn send_with(
        &self,
        method: &str,
        path: &str,
        grant_secret: &str,
        body: Option<&str>,
        timeout: Option<Duration>,
    ) -> std::io::Result<HttpResponse> {
        let mut request = format!(
            "{method} {path} HTTP/1.1\r\n\
             Host: {host}\r\n\
             Authorization: Bearer {secret}\r\n\
             Accept: application/json\r\n\
             Connection: close\r\n",
            method = method,
            path = path,
            host = self.host,
            secret = grant_secret,
        );
        if let Some(body) = body {
            request.push_str(&format!(
                "Content-Type: application/json\r\nContent-Length: {}\r\n",
                body.len()
            ));
        }
        request.push_str("\r\n");
        if let Some(body) = body {
            request.push_str(body);
        }

        let mut stream = match timeout {
            None => TcpStream::connect((self.host.as_str(), self.port))?,
            Some(limit) => {
                let addr = (self.host.as_str(), self.port)
                    .to_socket_addrs()?
                    .next()
                    .ok_or_else(|| {
                        std::io::Error::new(std::io::ErrorKind::NotFound, "host did not resolve")
                    })?;
                let stream = TcpStream::connect_timeout(&addr, limit)?;
                stream.set_read_timeout(Some(limit))?;
                stream.set_write_timeout(Some(limit))?;
                stream
            }
        };
        stream.write_all(request.as_bytes())?;
        let mut raw = String::new();
        stream.read_to_string(&mut raw)?; // Connection: close -> read to EOF
        parse_response(&raw)
    }
}

fn parse_response(raw: &str) -> std::io::Result<HttpResponse> {
    let status = raw
        .lines()
        .next()
        .and_then(|line| line.split_whitespace().nth(1))
        .and_then(|code| code.parse::<u16>().ok())
        .ok_or_else(|| {
            std::io::Error::new(std::io::ErrorKind::InvalidData, "no HTTP status line")
        })?;
    let (head, body) = raw.split_once("\r\n\r\n").unwrap_or((raw, ""));
    let chunked = head.lines().any(|line| {
        let line = line.to_ascii_lowercase();
        line.starts_with("transfer-encoding:") && line.contains("chunked")
    });
    let body = if chunked {
        decode_chunked(body)?
    } else {
        body.to_string()
    };
    Ok(HttpResponse { status, body })
}

/// Decodes an HTTP/1.1 chunked body: `<hex size>\r\n<data>\r\n ... 0\r\n\r\n`.
fn decode_chunked(mut rest: &str) -> std::io::Result<String> {
    let invalid = || std::io::Error::new(std::io::ErrorKind::InvalidData, "bad chunked body");
    let mut out = String::new();
    loop {
        let (size_line, after) = rest.split_once("\r\n").ok_or_else(invalid)?;
        let size_hex = size_line.split(';').next().unwrap_or("").trim();
        let size = usize::from_str_radix(size_hex, 16).map_err(|_| invalid())?;
        if size == 0 {
            return Ok(out);
        }
        let chunk = after.get(..size).ok_or_else(invalid)?;
        out.push_str(chunk);
        rest = after
            .get(size..)
            .and_then(|r| r.strip_prefix("\r\n"))
            .ok_or_else(invalid)?;
    }
}

/// Percent-encodes a query value (RFC 3986 unreserved characters pass through).
fn percent_encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}
