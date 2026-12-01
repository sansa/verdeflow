//! vf-agent. With `--attempt` and `--grant`, it runs the live loop against a
//! control plane; otherwise it runs an in-process demo of the lifecycle.

use std::time::{SystemTime, UNIX_EPOCH};

use verdeflow_agent::{
    run_attempt, AttemptAssignment, ControlPlaneClient, Grant, LoopOutcome, TargetAgent,
    WorkloadConfig,
};

fn now_s() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs()
}

fn arg(args: &[String], flag: &str) -> Option<String> {
    args.iter()
        .position(|a| a == flag)
        .and_then(|i| args.get(i + 1))
        .cloned()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    match (arg(&args, "--attempt"), arg(&args, "--grant")) {
        (Some(attempt_id), Some(grant_secret)) => run_live(&args, attempt_id, grant_secret),
        _ => run_demo(),
    }
}

fn run_live(args: &[String], attempt_id: String, grant_secret: String) {
    let host = arg(args, "--host").unwrap_or_else(|| "127.0.0.1".to_string());
    let port: u16 = arg(args, "--port")
        .and_then(|p| p.parse().ok())
        .unwrap_or(3000);
    let machine_identity = arg(args, "--machine").unwrap_or_else(|| "reg:host/pi-01".to_string());
    let fail = args.iter().any(|a| a == "--fail-workload");

    let client = ControlPlaneClient::new(&host, port);
    let assignment = AttemptAssignment {
        attempt_id,
        machine_identity,
        grant_secret,
    };
    let workload = WorkloadConfig {
        version: "sut@1.0.0".to_string(),
        iterations: 1_000_000,
        fail,
    };

    match run_attempt(&client, &assignment, &workload) {
        Ok(LoopOutcome::Completed) => {
            println!("attempt completed (control plane authorized start + complete)");
        }
        Ok(LoopOutcome::WorkloadFailed) => {
            eprintln!("workload failed; reported fail");
            std::process::exit(1);
        }
        Ok(LoopOutcome::Refused { operation, status }) => {
            eprintln!("control plane refused {operation}: HTTP {status}");
            std::process::exit(2);
        }
        Err(err) => {
            eprintln!("transport error: {err}");
            std::process::exit(3);
        }
    }
}

fn run_demo() {
    let now = now_s();
    let grant = Grant {
        machine_identity: "reg:host/pi-01".to_string(),
        attempt_ref: "attempt-0001".to_string(),
        resource_refs: vec!["reg:host/pi-01".to_string()],
        operations: vec!["prepare", "start", "progress", "stop", "complete"]
            .into_iter()
            .map(String::from)
            .collect(),
        fencing_token: 1,
        expires_at_s: now + 3600,
    };

    let mut agent = TargetAgent::enroll("reg:host/pi-01", grant).expect("enroll");
    agent
        .accept(
            &verdeflow_agent::Assignment {
                attempt_ref: "attempt-0001".to_string(),
                target_resources: vec!["reg:host/pi-01".to_string()],
            },
            now,
        )
        .expect("accept");
    agent.start("cmd-start-1", now).expect("start");
    agent
        .run_workload(
            &WorkloadConfig {
                version: "sut@1.0.0".to_string(),
                iterations: 1_000_000,
                fail: false,
            },
            now + 5,
        )
        .expect("run");
    agent.stop("cmd-stop-1", now + 6).expect("stop");

    match agent.report_completion(1, now + 7) {
        Ok(report) => println!(
            "completed: workload={} host={}/{} exit={} window={}s..{}s",
            report.workload_version,
            report.host.os,
            report.host.arch,
            report.exit_status,
            report.started_at_s,
            report.ended_at_s
        ),
        Err(err) => {
            eprintln!("attempt did not complete: {:?}", err);
            std::process::exit(1);
        }
    }
}
