//! A minimal std-only HTTP/1.1 client for reporting attempt operations to the
//! control plane's agent endpoint (`POST /api/agent/attempts/:id/events`). It
//! presents the agent's grant as a bearer token. Kept dependency-free so the
//! crate still builds offline; TLS/mTLS (#35), retries, and connection reuse are
//! out of scope here. The HTTP status carries the authorization decision.

use std::io::{Read, Write};
use std::net::TcpStream;

pub struct ControlPlaneClient {
    host: String,
    port: u16,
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
        let path = format!("/api/agent/attempts/{}/events", attempt_id);
        let body = format!(
            "{{\"machine_identity\":\"{}\",\"operation\":\"{}\"}}",
            json_escape(machine_identity),
            json_escape(operation)
        );
        let request = format!(
            "POST {path} HTTP/1.1\r\n\
             Host: {host}\r\n\
             Authorization: Bearer {secret}\r\n\
             Content-Type: application/json\r\n\
             Content-Length: {len}\r\n\
             Connection: close\r\n\
             \r\n\
             {body}",
            path = path,
            host = self.host,
            secret = grant_secret,
            len = body.len(),
            body = body
        );

        let mut stream = TcpStream::connect((self.host.as_str(), self.port))?;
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
    let body = raw.split("\r\n\r\n").nth(1).unwrap_or("").to_string();
    Ok(HttpResponse { status, body })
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
