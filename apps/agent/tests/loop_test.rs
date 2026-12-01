use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::thread::{self, JoinHandle};

use verdeflow_agent::{
    run_attempt, run_load_attempt, run_spec_load_attempt, AttemptAssignment, ControlPlaneClient,
    LoadConfig, LoopOutcome, WorkloadConfig,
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
    let mut a = AttemptAssignment::new("attempt-0001", "reg:host/pi-01", "vfgrant_x");
    a.ready.poll = std::time::Duration::from_millis(1);
    a.heartbeat = None; // scripted mocks expect exactly the lifecycle reports
    a
}

fn workload(fail: bool) -> WorkloadConfig {
    WorkloadConfig {
        version: "sut@1.0.0".to_string(),
        iterations: 1000,
        fail,
        busy_s: 0.0,
    }
}

#[test]
fn a_fully_authorized_loop_prepares_starts_stops_and_completes() {
    let ok = ("200 OK", "{}");
    let (port, server) = spawn_mock(vec![ok, ok, ok, ok]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_attempt(&client, &assignment(), &workload(false)).unwrap();

    assert_eq!(outcome, LoopOutcome::Completed);
    assert!(outcome.is_success());
    assert_eq!(
        server.join().unwrap(),
        vec!["prepare", "start", "stop", "complete"]
    );
}

#[test]
fn a_refused_acknowledgement_never_starts() {
    let (port, server) = spawn_mock(vec![("403 Forbidden", "{\"error\":\"machine_mismatch\"}")]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_attempt(&client, &assignment(), &workload(false)).unwrap();

    assert_eq!(
        outcome,
        LoopOutcome::Refused {
            operation: "prepare".to_string(),
            status: 403
        }
    );
    assert_eq!(server.join().unwrap(), vec!["prepare"]);
}

#[test]
fn start_waits_until_the_collector_is_acquiring() {
    let ok = ("200 OK", "{}");
    let waiting = (
        "409 Conflict",
        "{\"error\":\"collector_not_acquiring\",\"waiting\":[\"collector\"]}",
    );
    let (port, server) = spawn_mock(vec![ok, waiting, waiting, ok, ok, ok]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_attempt(&client, &assignment(), &workload(false)).unwrap();

    assert_eq!(outcome, LoopOutcome::Completed);
    assert_eq!(
        server.join().unwrap(),
        vec!["prepare", "start", "start", "start", "stop", "complete"]
    );
}

#[test]
fn a_participant_that_never_becomes_ready_gives_up_without_success() {
    let waiting = ("409 Conflict", "{\"error\":\"participants_not_ready\"}");
    let mut responses = vec![("200 OK", "{}")];
    responses.extend(std::iter::repeat(waiting).take(4));
    let (port, _server) = spawn_mock(responses);
    let client = ControlPlaneClient::new("127.0.0.1", port);
    let mut a = assignment();
    a.ready.timeout = std::time::Duration::from_millis(0);

    let outcome = run_attempt(&client, &a, &workload(false)).unwrap();

    assert_eq!(
        outcome,
        LoopOutcome::Refused {
            operation: "start".to_string(),
            status: 409
        }
    );
}

#[test]
fn a_fenced_complete_does_not_claim_success() {
    let ok = ("200 OK", "{}");
    let (port, server) = spawn_mock(vec![
        ok,
        ok,
        ok,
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
    assert_eq!(
        server.join().unwrap(),
        vec!["prepare", "start", "stop", "complete"]
    );
}

#[test]
fn a_failed_workload_reports_stop_then_fail() {
    let ok = ("200 OK", "{}");
    let (port, server) = spawn_mock(vec![ok, ok, ok, ok]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_attempt(&client, &assignment(), &workload(true)).unwrap();

    assert_eq!(outcome, LoopOutcome::WorkloadFailed);
    assert_eq!(
        server.join().unwrap(),
        vec!["prepare", "start", "stop", "fail"]
    );
}

/// A mock control plane that answers every request by operation, until it sees
/// `until`; returns (operation, command_id) per request in arrival order.
fn spawn_open_mock(
    respond: fn(&str) -> (&'static str, &'static str),
    until: &'static str,
) -> (u16, JoinHandle<Vec<(String, String)>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let handle = thread::spawn(move || {
        let mut seen = Vec::new();
        loop {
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
            let body = String::from_utf8_lossy(&raw).to_string();
            let field = |name: &str| {
                body.split(&format!("\"{name}\":\""))
                    .nth(1)
                    .and_then(|s| s.split('"').next())
                    .unwrap_or("")
                    .to_string()
            };
            let operation = field("operation");
            let (status, reply) = respond(&operation);
            let mut stream = stream;
            let response = format!(
                "HTTP/1.1 {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                status,
                reply.len(),
                reply
            );
            stream.write_all(response.as_bytes()).unwrap();
            seen.push((operation.clone(), field("command_id")));
            if operation == until {
                return seen;
            }
        }
    });
    (port, handle)
}

#[test]
fn heartbeats_are_sent_during_the_workload_each_with_its_own_command_id() {
    let (port, server) = spawn_open_mock(|_| ("200 OK", "{}"), "complete");
    let client = ControlPlaneClient::new("127.0.0.1", port);
    let mut a = assignment();
    a.heartbeat = Some(std::time::Duration::from_millis(20));
    let mut w = workload(false);
    w.busy_s = 0.15;

    let outcome = run_attempt(&client, &a, &w).unwrap();

    assert_eq!(outcome, LoopOutcome::Completed);
    let seen = server.join().unwrap();
    let beats: Vec<&String> = seen
        .iter()
        .filter(|(op, _)| op == "heartbeat")
        .map(|(_, id)| id)
        .collect();
    assert!(beats.len() >= 3, "expected heartbeats, saw {seen:?}");
    assert_eq!(beats[0], "target:heartbeat:1");
    let mut unique = beats.clone();
    unique.dedup();
    assert_eq!(unique.len(), beats.len(), "command ids are unique");
    // Heartbeats happen only between start and stop.
    let lifecycle: Vec<&str> = seen
        .iter()
        .map(|(op, _)| op.as_str())
        .filter(|op| *op != "heartbeat")
        .collect();
    assert_eq!(lifecycle, vec!["prepare", "start", "stop", "complete"]);
    let start = seen.iter().position(|(op, _)| op == "start").unwrap();
    let stop = seen.iter().position(|(op, _)| op == "stop").unwrap();
    assert!(seen
        .iter()
        .enumerate()
        .all(|(i, (op, _))| op != "heartbeat" || (i > start && i < stop)));
}

#[test]
fn a_refused_heartbeat_stops_heartbeats_without_failing_the_phase() {
    let (port, server) = spawn_open_mock(
        |op| {
            if op == "heartbeat" {
                ("409 Conflict", "{\"error\":\"attempt_concluded\"}")
            } else {
                ("200 OK", "{}")
            }
        },
        "complete",
    );
    let client = ControlPlaneClient::new("127.0.0.1", port);
    let mut a = assignment();
    a.heartbeat = Some(std::time::Duration::from_millis(10));
    let mut w = workload(false);
    w.busy_s = 0.1;

    assert_eq!(
        run_attempt(&client, &a, &w).unwrap(),
        LoopOutcome::Completed
    );
    let beats = server
        .join()
        .unwrap()
        .iter()
        .filter(|(op, _)| op == "heartbeat")
        .count();
    assert_eq!(beats, 1, "the first refusal ends the heartbeats");
}

#[test]
fn the_target_stop_waits_while_load_is_still_applied() {
    let (port, server) = spawn_mock(vec![
        ("200 OK", "{}"),
        ("200 OK", "{}"),
        ("409 Conflict", "{\"error\":\"load_still_applied\"}"),
        ("409 Conflict", "{\"error\":\"load_still_applied\"}"),
        ("200 OK", "{}"),
        ("200 OK", "{}"),
    ]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_attempt(&client, &assignment(), &workload(false)).unwrap();

    assert_eq!(outcome, LoopOutcome::Completed);
    assert_eq!(
        server.join().unwrap(),
        vec!["prepare", "start", "stop", "stop", "stop", "complete"]
    );
}

#[test]
fn the_load_generator_starts_once_the_target_runs_then_stops_and_completes() {
    let (port, server) = spawn_mock(vec![
        ("200 OK", "{}"),
        ("409 Conflict", "{\"error\":\"target_not_running\"}"),
        ("200 OK", "{}"),
        ("200 OK", "{}"),
        ("200 OK", "{}"),
    ]);
    let client = ControlPlaneClient::new("127.0.0.1", port);
    let load = LoadConfig {
        duration: std::time::Duration::from_millis(20),
        http: None,
    };

    let outcome = run_load_attempt(&client, &assignment(), &load).unwrap();

    assert_eq!(outcome, LoopOutcome::Completed);
    assert_eq!(
        server.join().unwrap(),
        vec!["prepare", "start", "start", "stop", "complete"]
    );
}

#[test]
fn a_spec_driven_idle_baseline_warms_up_then_measures_and_reports_idle() {
    let spec = r#"{"mode":"idle","warmup_s":0.02,"duration_s":0.02,"concurrency":2,"target":{"host":"127.0.0.1","port":9},"requests":[{"path":"/x"}]}"#;
    let ok = ("200 OK", "{}");
    let (port, server) = spawn_mock(vec![
        ("200 OK", spec),
        ok,
        ("409 Conflict", "{\"error\":\"target_not_running\"}"),
        ok,
        ok,
        ok,
        ok,
    ]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_spec_load_attempt(&client, &assignment()).unwrap();

    assert_eq!(outcome, LoopOutcome::Completed);
    // The spec GET has no body; the rest are reports: warmup retried until the target runs.
    assert_eq!(
        server.join().unwrap(),
        vec!["prepare", "warmup", "warmup", "start", "stop", "complete"]
    );
}

#[test]
fn a_refused_load_spec_starts_nothing() {
    let (port, server) = spawn_mock(vec![(
        "422 Unprocessable Entity",
        "{\"error\":\"no_load_workload\"}",
    )]);
    let client = ControlPlaneClient::new("127.0.0.1", port);
    let outcome = run_spec_load_attempt(&client, &assignment()).unwrap();
    assert_eq!(
        outcome,
        LoopOutcome::Refused {
            operation: "load_spec".to_string(),
            status: 422
        }
    );
    assert!(server.join().unwrap().is_empty());
}
