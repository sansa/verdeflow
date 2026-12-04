//! vf-agent. With `--attempt` and `--grant`, it runs the live loop against a
//! control plane — the simulated target workload, or with `--measure` a real
//! collector measurement on this host (#85), or with `--load-seconds` the load
//! generator's load phase: with `--load-url http://host:port/base` it sends
//! real GET requests (`--load-paths a,b`, `--load-concurrency N`), without it
//! the phase is only timed (an idle baseline). With `--load-generator` the load
//! generator is driven by the manifest instead: it fetches its load spec (the
//! request mix, warm-up, window, baseline or not) from the control plane.
//! Otherwise it runs an in-process demo of the lifecycle. `--heartbeat-interval
//! S` sets the heartbeat interval during long phases (default 5 s; 0 disables).
//! The grant may be given in VF_AGENT_GRANT instead of `--grant`.
//!
//! `--daemon` runs the always-on device agent (see `daemon.rs`): it reads its
//! device token from VF_AGENT_TOKEN (or `--token-file PATH`), the control plane
//! from `--host`/`--port` (or VF_CONTROL_PLANE=host:port), heartbeats, and starts
//! the roles assigned to this host. `--inventory` prints this host's inventory
//! (OS, CPU, memory, board, detected measurement sources) as JSON and exits.

use std::time::{SystemTime, UNIX_EPOCH};

use verdeflow_agent::{
    run_attempt, run_load_attempt, run_measured_attempt, run_spec_load_attempt, AttemptAssignment,
    CommandMeasurer, ControlPlaneClient, Grant, HttpLoad, LoadConfig, LoopOutcome, TargetAgent,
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
    if args.iter().any(|a| a == "--inventory") {
        let python = python_arg(&args);
        println!(
            "{}",
            verdeflow_agent::inventory::collect(&verdeflow_agent::inventory::LocalSystem, &python)
                .dump()
        );
        return;
    }
    if args.iter().any(|a| a == "--daemon") {
        run_daemon(&args);
    }
    // The grant may come from VF_AGENT_GRANT instead of argv, so it is not
    // visible in the process list.
    let grant = arg(&args, "--grant").or_else(|| {
        std::env::var("VF_AGENT_GRANT")
            .ok()
            .filter(|g| !g.is_empty())
    });
    match (arg(&args, "--attempt"), grant) {
        (Some(attempt_id), Some(grant_secret)) => run_live(&args, attempt_id, grant_secret),
        (Some(_), None) => {
            // Never fall back to the demo when an attempt was asked for: the
            // control plane would see nothing and fail the attempt later.
            eprintln!(
                "error: --attempt needs a grant: pass --grant or export VF_AGENT_GRANT (an unexported shell variable is not seen)"
            );
            std::process::exit(2);
        }
        _ => run_demo(),
    }
}

fn python_arg(args: &[String]) -> String {
    arg(args, "--python")
        .or_else(|| std::env::var("VERDEFLOW_PYTHON").ok())
        .unwrap_or_else(|| "python3".to_string())
}

fn run_daemon(args: &[String]) -> ! {
    let token = match arg(args, "--token-file") {
        Some(path) => std::fs::read_to_string(&path).unwrap_or_else(|e| {
            eprintln!("error: cannot read token file {path}: {e}");
            std::process::exit(2);
        }),
        None => std::env::var("VF_AGENT_TOKEN").unwrap_or_default(),
    };
    let token = token.trim().to_string();
    if !token.starts_with("vfdev_") {
        eprintln!(
            "error: --daemon needs a device token (vfdev_…) in VF_AGENT_TOKEN or --token-file"
        );
        std::process::exit(2);
    }
    let control_plane = std::env::var("VF_CONTROL_PLANE").ok();
    let (env_host, env_port) = control_plane
        .as_deref()
        .and_then(|cp| cp.rsplit_once(':'))
        .map(|(h, p)| (Some(h.to_string()), p.parse().ok()))
        .unwrap_or((None, None));
    let host = arg(args, "--host").or(env_host).unwrap_or_else(|| {
        eprintln!(
            "error: --daemon needs the control plane: --host/--port or VF_CONTROL_PLANE=host:port"
        );
        std::process::exit(2);
    });
    let port = arg(args, "--port")
        .and_then(|p| p.parse().ok())
        .or(env_port)
        .unwrap_or(3000);
    let repo_root = arg(args, "--repo-root")
        .or_else(|| std::env::var("VERDEFLOW_REPO_ROOT").ok())
        .unwrap_or_else(|| ".".to_string());
    verdeflow_agent::daemon::run(verdeflow_agent::daemon::DaemonConfig {
        host,
        port,
        token,
        python: python_arg(args),
        repo_root,
    })
}

fn run_live(args: &[String], attempt_id: String, grant_secret: String) {
    let host = arg(args, "--host").unwrap_or_else(|| "127.0.0.1".to_string());
    let port: u16 = arg(args, "--port")
        .and_then(|p| p.parse().ok())
        .unwrap_or(3000);
    let machine_identity = arg(args, "--machine").unwrap_or_else(|| "reg:host/pi-01".to_string());
    let fail = args.iter().any(|a| a == "--fail-workload");

    let client = ControlPlaneClient::new(&host, port);
    let mut assignment = AttemptAssignment::new(&attempt_id, &machine_identity, &grant_secret);
    if let Some(seconds) = arg(args, "--ready-timeout").and_then(|s| s.parse::<f64>().ok()) {
        assignment.ready.timeout = std::time::Duration::from_secs_f64(seconds);
    }
    if let Some(seconds) = arg(args, "--heartbeat-interval").and_then(|s| s.parse::<f64>().ok()) {
        assignment.heartbeat = (seconds > 0.0).then(|| std::time::Duration::from_secs_f64(seconds));
    }
    let load_seconds = arg(args, "--load-seconds").and_then(|s| s.parse::<f64>().ok());
    let outcome = if args.iter().any(|a| a == "--load-generator") {
        // Driven by the manifest: the control plane's load spec says what to send.
        run_spec_load_attempt(&client, &assignment)
    } else if let Some(seconds) = load_seconds {
        let http = match arg(args, "--load-url") {
            Some(url) => {
                let paths: Vec<String> = arg(args, "--load-paths")
                    .map(|p| {
                        p.split(',')
                            .map(|s| s.trim().to_string())
                            .filter(|s| !s.is_empty())
                            .collect()
                    })
                    .unwrap_or_default();
                let concurrency = arg(args, "--load-concurrency")
                    .and_then(|c| c.parse().ok())
                    .unwrap_or(4);
                match HttpLoad::from_url(&url, &paths, concurrency) {
                    Ok(load) => Some(load),
                    Err(error) => {
                        eprintln!("{error}");
                        std::process::exit(2);
                    }
                }
            }
            None => None,
        };
        run_load_attempt(
            &client,
            &assignment,
            &LoadConfig {
                duration: std::time::Duration::from_secs_f64(seconds.max(0.0)),
                http,
            },
        )
    } else if args.iter().any(|a| a == "--measure") {
        // The measure pipeline from a repository checkout on this host.
        let python = arg(args, "--python")
            .or_else(|| std::env::var("VERDEFLOW_PYTHON").ok())
            .unwrap_or_else(|| "python3".to_string());
        let repo_root = arg(args, "--repo-root")
            .or_else(|| std::env::var("VERDEFLOW_REPO_ROOT").ok())
            .unwrap_or_else(|| ".".to_string());
        run_measured_attempt(
            &client,
            &assignment,
            &CommandMeasurer::python(&python, &repo_root),
        )
    } else {
        let workload = WorkloadConfig {
            version: "sut@1.0.0".to_string(),
            iterations: 1_000_000,
            fail,
            busy_s: arg(args, "--workload-seconds")
                .and_then(|v| v.parse().ok())
                .unwrap_or(0.0),
        };
        run_attempt(&client, &assignment, &workload)
    };

    match outcome {
        Ok(LoopOutcome::Completed) => {
            println!("attempt completed (control plane authorized start + complete)");
        }
        Ok(LoopOutcome::Measured { response }) => {
            println!("measurement uploaded; control plane finalized the attempt: {response}");
        }
        Ok(LoopOutcome::WorkloadFailed) => {
            eprintln!("workload failed; reported fail");
            std::process::exit(1);
        }
        Ok(LoopOutcome::MeasurementFailed { error }) => {
            eprintln!("measurement failed; reported fail: {error}");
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
                busy_s: 0.0,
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
