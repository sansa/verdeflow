use verdeflow_agent::{AgentError, Assignment, AttemptState, Grant, TargetAgent, WorkloadConfig};

const NOW: u64 = 1_000_000;

fn grant() -> Grant {
    Grant {
        machine_identity: "reg:host/pi-01".to_string(),
        attempt_ref: "attempt-0001".to_string(),
        resource_refs: vec!["reg:host/pi-01".to_string()],
        operations: vec!["start", "progress", "stop", "complete"]
            .into_iter()
            .map(String::from)
            .collect(),
        fencing_token: 2,
        expires_at_s: NOW + 3600,
    }
}

fn assignment() -> Assignment {
    Assignment {
        attempt_ref: "attempt-0001".to_string(),
        target_resources: vec!["reg:host/pi-01".to_string()],
    }
}

fn workload(fail: bool) -> WorkloadConfig {
    WorkloadConfig {
        version: "sut@1.0.0".to_string(),
        iterations: 1000,
        fail,
        busy_s: 0.0,
    }
}

fn accepted_agent() -> TargetAgent {
    let mut agent = TargetAgent::enroll("reg:host/pi-01", grant()).unwrap();
    agent.accept(&assignment(), NOW).unwrap();
    agent
}

#[test]
fn enroll_requires_the_grant_to_match_the_machine() {
    assert_eq!(
        TargetAgent::enroll("reg:host/other", grant()).unwrap_err(),
        AgentError::WrongMachine
    );
}

#[test]
fn accepts_only_its_assigned_attempt_and_granted_resources() {
    let mut agent = TargetAgent::enroll("reg:host/pi-01", grant()).unwrap();

    let wrong_attempt = Assignment {
        attempt_ref: "attempt-9999".to_string(),
        target_resources: vec![],
    };
    assert_eq!(
        agent.accept(&wrong_attempt, NOW).unwrap_err(),
        AgentError::WrongAttempt
    );

    let wrong_resource = Assignment {
        attempt_ref: "attempt-0001".to_string(),
        target_resources: vec!["reg:host/not-granted".to_string()],
    };
    assert_eq!(
        agent.accept(&wrong_resource, NOW).unwrap_err(),
        AgentError::ResourceNotGranted
    );

    assert!(agent.accept(&assignment(), NOW).is_ok());
    assert_eq!(agent.state(), AttemptState::Accepted);
}

#[test]
fn lifecycle_events_are_idempotent_on_the_command_id() {
    let mut agent = accepted_agent();
    agent.start("cmd-1", NOW).unwrap();
    agent.start("cmd-1", NOW).unwrap(); // replay is a no-op
    assert_eq!(agent.state(), AttemptState::Running);

    // a different start command after Running is an invalid transition
    assert_eq!(
        agent.start("cmd-2", NOW).unwrap_err(),
        AgentError::InvalidTransition
    );

    agent.progress("p-1", NOW).unwrap();
    agent.progress("p-1", NOW).unwrap();
    agent.stop("s-1", NOW).unwrap();
    agent.stop("s-1", NOW).unwrap();
    assert_eq!(agent.state(), AttemptState::Stopped);
}

#[test]
fn a_simulated_run_captures_version_timing_host_and_exit() {
    let mut agent = accepted_agent();
    agent.start("cmd-1", NOW).unwrap();
    agent.run_workload(&workload(false), NOW + 10).unwrap();
    agent.stop("s-1", NOW + 11).unwrap();

    let report = agent.report_completion(2, NOW + 12).unwrap();
    assert_eq!(report.workload_version, "sut@1.0.0");
    assert_eq!(report.started_at_s, NOW);
    assert_eq!(report.ended_at_s, NOW + 10);
    assert!(report.ended_at_s >= report.started_at_s);
    assert!(!report.host.arch.is_empty() && !report.host.os.is_empty());
    assert_eq!(report.exit_status, 0);
    assert_eq!(agent.state(), AttemptState::Completed);
}

#[test]
fn a_cancelled_attempt_cannot_report_success() {
    let mut agent = accepted_agent();
    agent.start("cmd-1", NOW).unwrap();
    agent.run_workload(&workload(false), NOW + 10).unwrap();
    agent.cancel();

    assert_eq!(
        agent.report_completion(2, NOW + 11).unwrap_err(),
        AgentError::Cancelled
    );
    assert_eq!(agent.state(), AttemptState::Failed);
}

#[test]
fn a_stale_attempt_fenced_by_a_newer_lease_cannot_report_success() {
    let mut agent = accepted_agent();
    agent.start("cmd-1", NOW).unwrap();
    agent.run_workload(&workload(false), NOW + 10).unwrap();

    // the control plane reports a higher current fencing token: this grant's
    // lease was superseded.
    assert_eq!(
        agent.report_completion(5, NOW + 11).unwrap_err(),
        AgentError::Stale
    );
    assert_eq!(agent.state(), AttemptState::Failed);
}

#[test]
fn an_expired_grant_cannot_act_or_complete() {
    let mut agent = accepted_agent();
    assert_eq!(
        agent.start("cmd-1", NOW + 4000).unwrap_err(),
        AgentError::Expired
    );
}

#[test]
fn a_failed_workload_does_not_report_success() {
    let mut agent = accepted_agent();
    agent.start("cmd-1", NOW).unwrap();
    agent.run_workload(&workload(true), NOW + 10).unwrap();
    assert_eq!(
        agent.report_completion(2, NOW + 11).unwrap_err(),
        AgentError::WorkloadFailed
    );
    assert_eq!(agent.state(), AttemptState::Failed);
}
