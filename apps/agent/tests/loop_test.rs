use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::thread::{self, JoinHandle};

use verdeflow_agent::{
    run_attempt, AttemptAssignment, ControlPlaneClient, LoopOutcome, WorkloadConfig,
};

/// A mock control plane: serves one scripted (status, body) per connection, in
/// order, and returns the operations it received (one per request).
fn spawn_mock(responses: Vec<(&'static str, &'static str)>) -> (u16, JoinHandle<Vec<String>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let handle = thread::spawn(move || {
        let mut operations = Vec::new();
        for (status_line, body) in responses {
            let (stream, _) = listener.accept().unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut content_length = 0usize;
            loop {
                let mut line = String::new();
                reader.read_line(&mut line).unwrap();
                if line.to_ascii_lowercase().starts_with("content-length:") {
                    content_length = line.split(':').nth(1).unwrap().trim().parse().unwrap();
                }
                if line == "\r\n" {
                    break;
                }
            }
            let mut raw = vec![0u8; content_length];
            reader.read_exact(&mut raw).unwrap();
            let body_str = String::from_utf8_lossy(&raw);
            // crude extraction of "operation":"X"
            if let Some(op) = body_str
                .split("\"operation\":\"")
                .nth(1)
                .and_then(|s| s.split('"').next())
            {
                operations.push(op.to_string());
            }
            let mut stream = stream;
            let response = format!(
                "HTTP/1.1 {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                status_line,
                body.len(),
                body
            );
            stream.write_all(response.as_bytes()).unwrap();
        }
        operations
    });
    (port, handle)
}

fn assignment() -> AttemptAssignment {
    AttemptAssignment {
        attempt_id: "attempt-0001".to_string(),
        machine_identity: "reg:host/pi-01".to_string(),
        grant_secret: "vfgrant_x".to_string(),
    }
}

fn workload(fail: bool) -> WorkloadConfig {
    WorkloadConfig {
        version: "sut@1.0.0".to_string(),
        iterations: 1000,
        fail,
    }
}

#[test]
fn a_fully_authorized_loop_completes_reporting_start_then_complete() {
    let (port, server) = spawn_mock(vec![("200 OK", "{}"), ("200 OK", "{}")]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_attempt(&client, &assignment(), &workload(false)).unwrap();

    assert_eq!(outcome, LoopOutcome::Completed);
    assert!(outcome.is_success());
    assert_eq!(server.join().unwrap(), vec!["start", "complete"]);
}

#[test]
fn a_refusal_at_start_aborts_before_the_workload() {
    let (port, server) = spawn_mock(vec![("403 Forbidden", "{\"error\":\"machine_mismatch\"}")]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_attempt(&client, &assignment(), &workload(false)).unwrap();

    assert_eq!(
        outcome,
        LoopOutcome::Refused {
            operation: "start".to_string(),
            status: 403
        }
    );
    assert!(!outcome.is_success());
    assert_eq!(server.join().unwrap(), vec!["start"]); // never reported complete
}

#[test]
fn a_fenced_complete_does_not_claim_success() {
    let (port, server) = spawn_mock(vec![
        ("200 OK", "{}"),
        ("409 Conflict", "{\"error\":\"lease_fenced\"}"),
    ]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_attempt(&client, &assignment(), &workload(false)).unwrap();

    assert_eq!(
        outcome,
        LoopOutcome::Refused {
            operation: "complete".to_string(),
            status: 409
        }
    );
    assert!(!outcome.is_success());
    assert_eq!(server.join().unwrap(), vec!["start", "complete"]);
}

#[test]
fn a_failed_workload_reports_fail() {
    let (port, server) = spawn_mock(vec![("200 OK", "{}"), ("200 OK", "{}")]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_attempt(&client, &assignment(), &workload(true)).unwrap();

    assert_eq!(outcome, LoopOutcome::WorkloadFailed);
    assert_eq!(server.join().unwrap(), vec!["start", "fail"]);
}
