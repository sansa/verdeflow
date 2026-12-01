use std::cell::RefCell;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::thread::{self, JoinHandle};

use verdeflow_agent::{
    run_measured_attempt, AttemptAssignment, CommandMeasurer, ControlPlaneClient, LoopOutcome,
    Measurer,
};

const SPEC: &str = r#"{"source":"rapl","window_s":5,"channel_ref":"reg:channel/package-0"}"#;
const MEASUREMENT: &str =
    r#"{"canonical_samples":{"schema_version":"0.1.0","stream":{},"samples":[]},"raw":[]}"#;

/// One received request: (request line, body).
type Received = (String, String);

/// A mock control plane: serves one scripted (status, body) per connection, in
/// order, and returns every request it received.
fn spawn_mock(responses: Vec<(&'static str, &'static str)>) -> (u16, JoinHandle<Vec<Received>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let handle = thread::spawn(move || {
        let mut received = Vec::new();
        for (status_line, body) in responses {
            let (stream, _) = listener.accept().unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut request_line = String::new();
            reader.read_line(&mut request_line).unwrap();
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
            received.push((
                request_line.trim().to_string(),
                String::from_utf8_lossy(&raw).to_string(),
            ));
            let mut stream = stream;
            let response = format!(
                "HTTP/1.1 {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                status_line,
                body.len(),
                body
            );
            stream.write_all(response.as_bytes()).unwrap();
        }
        received
    });
    (port, handle)
}

fn assignment() -> AttemptAssignment {
    let mut a = AttemptAssignment::new("attempt-0001", "reg:host/linux-01", "vfgrant_x");
    a.ready.poll = std::time::Duration::from_millis(1);
    a
}

/// A measurer that records the spec it was given and returns a fixed result.
struct FakeMeasurer {
    result: Result<String, String>,
    specs: RefCell<Vec<String>>,
}

impl FakeMeasurer {
    fn ok() -> Self {
        FakeMeasurer {
            result: Ok(MEASUREMENT.to_string()),
            specs: RefCell::new(Vec::new()),
        }
    }
    fn failing(error: &str) -> Self {
        FakeMeasurer {
            result: Err(error.to_string()),
            specs: RefCell::new(Vec::new()),
        }
    }
}

impl Measurer for FakeMeasurer {
    fn measure(&self, spec_json: &str) -> Result<String, String> {
        self.specs.borrow_mut().push(spec_json.to_string());
        self.result.clone()
    }
}

fn operation(body: &str) -> Option<&str> {
    body.split("\"operation\":\"")
        .nth(1)
        .and_then(|s| s.split('"').next())
}

#[test]
fn a_measured_attempt_fetches_the_spec_measures_and_uploads() {
    let (port, server) = spawn_mock(vec![
        ("200 OK", "{}"),
        ("200 OK", SPEC),
        ("200 OK", "{}"),
        ("200 OK", "{}"),
        (
            "201 Created",
            r#"{"result":{"measurement_outcome":"valid"}}"#,
        ),
    ]);
    let client = ControlPlaneClient::new("127.0.0.1", port);
    let measurer = FakeMeasurer::ok();

    let outcome = run_measured_attempt(&client, &assignment(), &measurer).unwrap();

    assert!(outcome.is_success());
    assert_eq!(
        outcome,
        LoopOutcome::Measured {
            response: r#"{"result":{"measurement_outcome":"valid"}}"#.to_string()
        }
    );
    assert_eq!(
        *measurer.specs.borrow(),
        vec![SPEC.to_string()],
        "the spec is passed through verbatim"
    );

    let received = server.join().unwrap();
    assert_eq!(
        received[1].0,
        "GET /api/agent/attempts/attempt-0001/measurement_spec?machine_identity=reg%3Ahost%2Flinux-01 HTTP/1.1"
    );
    assert_eq!(operation(&received[2].1), Some("start"));
    assert_eq!(operation(&received[3].1), Some("collect"));
    assert_eq!(
        received[4].0,
        "POST /api/agent/attempts/attempt-0001/measurements HTTP/1.1"
    );
    assert_eq!(
        received[4].1,
        format!(r#"{{"machine_identity":"reg:host/linux-01","measurement":{MEASUREMENT}}}"#)
    );
}

#[test]
fn a_refused_spec_never_starts_or_measures() {
    let (port, server) = spawn_mock(vec![
        ("200 OK", "{}"),
        ("403 Forbidden", r#"{"error":"operation_not_permitted"}"#),
    ]);
    let client = ControlPlaneClient::new("127.0.0.1", port);
    let measurer = FakeMeasurer::ok();

    let outcome = run_measured_attempt(&client, &assignment(), &measurer).unwrap();

    assert_eq!(
        outcome,
        LoopOutcome::Refused {
            operation: "prepare".to_string(),
            status: 403
        }
    );
    assert!(measurer.specs.borrow().is_empty());
    assert_eq!(server.join().unwrap().len(), 2);
}

#[test]
fn a_failed_measurement_reports_fail_and_uploads_nothing() {
    let (port, server) = spawn_mock(vec![
        ("200 OK", "{}"),
        ("200 OK", SPEC),
        ("200 OK", "{}"),
        ("200 OK", "{}"),
        ("200 OK", "{}"),
    ]);
    let client = ControlPlaneClient::new("127.0.0.1", port);
    let measurer = FakeMeasurer::failing("rapl measurement failed: Permission denied");

    let outcome = run_measured_attempt(&client, &assignment(), &measurer).unwrap();

    assert_eq!(
        outcome,
        LoopOutcome::MeasurementFailed {
            error: "rapl measurement failed: Permission denied".to_string()
        }
    );
    assert!(!outcome.is_success());
    let received = server.join().unwrap();
    assert_eq!(operation(&received[4].1), Some("fail"));
    assert!(received
        .iter()
        .all(|(line, _)| !line.contains("/measurements ")));
}

#[test]
fn a_fenced_upload_does_not_claim_success() {
    let (port, server) = spawn_mock(vec![
        ("200 OK", "{}"),
        ("200 OK", SPEC),
        ("200 OK", "{}"),
        ("200 OK", "{}"),
        ("409 Conflict", r#"{"error":"lease_fenced"}"#),
    ]);
    let client = ControlPlaneClient::new("127.0.0.1", port);

    let outcome = run_measured_attempt(&client, &assignment(), &FakeMeasurer::ok()).unwrap();

    assert_eq!(
        outcome,
        LoopOutcome::Refused {
            operation: "finalize".to_string(),
            status: 409
        }
    );
    assert!(!outcome.is_success());
    server.join().unwrap();
}

#[test]
fn a_refused_start_measures_nothing() {
    let (port, server) = spawn_mock(vec![
        ("200 OK", "{}"),
        ("200 OK", SPEC),
        ("409 Conflict", r#"{"error":"lease_fenced"}"#),
    ]);
    let client = ControlPlaneClient::new("127.0.0.1", port);
    let measurer = FakeMeasurer::ok();

    let outcome = run_measured_attempt(&client, &assignment(), &measurer).unwrap();

    assert_eq!(
        outcome,
        LoopOutcome::Refused {
            operation: "start".to_string(),
            status: 409
        }
    );
    assert!(measurer.specs.borrow().is_empty());
    server.join().unwrap();
}

#[test]
fn the_command_measurer_pipes_the_spec_through_a_subprocess() {
    let echo = CommandMeasurer {
        program: "sh".to_string(),
        args: vec!["-c".to_string(), "cat".to_string()],
        envs: vec![],
    };
    assert_eq!(echo.measure(SPEC), Ok(SPEC.to_string()));
}

#[test]
fn the_command_measurer_reports_a_non_zero_exit_with_stderr() {
    let failing = CommandMeasurer {
        program: "sh".to_string(),
        args: vec![
            "-c".to_string(),
            "cat >/dev/null; echo 'rapl measurement failed' >&2; exit 1".to_string(),
        ],
        envs: vec![],
    };
    let error = failing.measure(SPEC).unwrap_err();
    assert!(error.contains("exited with 1"), "{error}");
    assert!(error.contains("rapl measurement failed"), "{error}");
}

#[test]
fn the_python_measurer_targets_the_collector_module_from_the_repo() {
    let m = CommandMeasurer::python("/opt/venv/bin/python", "/srv/verdeflow/");
    assert_eq!(m.program, "/opt/venv/bin/python");
    assert_eq!(m.args, vec!["-m", "verdeflow_collector.measure"]);
    assert_eq!(
        m.envs,
        vec![(
            "PYTHONPATH".to_string(),
            "/srv/verdeflow/apps/collector/src:/srv/verdeflow/apps/analysis/src".to_string()
        )]
    );
}
