//! Demo driver: run one simulated attempt through the target agent lifecycle.

use std::time::{SystemTime, UNIX_EPOCH};

use verdeflow_agent::{Assignment, Grant, TargetAgent, WorkloadConfig};

fn now_s() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs()
}

fn main() {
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
            &Assignment {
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
