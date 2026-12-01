use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::thread::{self, JoinHandle};

use verdeflow_agent::ControlPlaneClient;

/// A one-shot in-process HTTP server: accepts one request, returns the given
/// status line + JSON body, and hands the full received request back to the test.
fn spawn_mock(status_line: &'static str, response_body: &'static str) -> (u16, JoinHandle<String>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let handle = thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        let mut reader = BufReader::new(stream.try_clone().unwrap());

        let mut request = String::new();
        let mut content_length = 0usize;
        loop {
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            if line.to_ascii_lowercase().starts_with("content-length:") {
                content_length = line.split(':').nth(1).unwrap().trim().parse().unwrap();
            }
            request.push_str(&line);
            if line == "\r\n" {
                break; // end of headers
            }
        }
        let mut body = vec![0u8; content_length];
        reader.read_exact(&mut body).unwrap();
        request.push_str(&String::from_utf8_lossy(&body));

        let mut stream = stream;
        let response = format!(
            "HTTP/1.1 {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            status_line,
            response_body.len(),
            response_body
        );
        stream.write_all(response.as_bytes()).unwrap();
        request
    });
    (port, handle)
}

#[test]
fn reports_a_well_formed_event_and_surfaces_a_200() {
    let (port, server) = spawn_mock(
        "200 OK",
        "{\"allowed\":true,\"attempt\":{\"state\":\"running\"}}",
    );
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let resp = client
        .report_event("attempt-0001", "reg:host/pi-01", "start", "vfgrant_secret")
        .unwrap();

    assert_eq!(resp.status, 200);
    assert!(resp.authorized());
    assert!(resp.body.contains("running"));

    let request = server.join().unwrap();
    assert!(request.starts_with("POST /api/agent/attempts/attempt-0001/events HTTP/1.1"));
    assert!(request.contains("Authorization: Bearer vfgrant_secret"));
    assert!(request.contains("\"operation\":\"start\""));
    assert!(request.contains("\"machine_identity\":\"reg:host/pi-01\""));
}

#[test]
fn surfaces_a_409_as_fenced_and_not_authorized() {
    let (port, server) = spawn_mock("409 Conflict", "{\"error\":\"lease_fenced\"}");
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let resp = client
        .report_event("attempt-0001", "reg:host/pi-01", "complete", "vfgrant_x")
        .unwrap();

    assert_eq!(resp.status, 409);
    assert!(resp.fenced());
    assert!(!resp.authorized());
    assert!(resp.body.contains("lease_fenced"));
    server.join().unwrap();
}

#[test]
fn escapes_special_characters_in_the_json_body() {
    let (port, server) = spawn_mock("200 OK", "{}");
    let client = ControlPlaneClient::new("127.0.0.1", port);

    client
        .report_event("a-1", "reg:host/\"quote\\slash", "start", "vfgrant_x")
        .unwrap();

    let request = server.join().unwrap();
    assert!(request.contains("\\\"quote\\\\slash"));
}
