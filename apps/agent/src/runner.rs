//! The live attempt loop: drive one attempt against a running control plane.
//! Report `start`, run the bounded workload, then report `complete` (or `fail`),
//! each over the HTTP transport to the grant-authorized agent endpoint. The
//! control plane is the state authority: a refusal (fenced, forbidden, …) at any
//! step aborts the loop without claiming success.

use crate::transport::ControlPlaneClient;
use crate::WorkloadConfig;

#[derive(Clone, Debug)]
pub struct AttemptAssignment {
    pub attempt_id: String,
    pub machine_identity: String,
    pub grant_secret: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LoopOutcome {
    /// Workload succeeded and `complete` was authorized.
    Completed,
    /// Workload failed and `fail` was authorized.
    WorkloadFailed,
    /// The control plane refused an operation; no success is claimed.
    Refused { operation: String, status: u16 },
}

impl LoopOutcome {
    pub fn is_success(&self) -> bool {
        matches!(self, LoopOutcome::Completed)
    }
}

pub fn run_attempt(
    client: &ControlPlaneClient,
    assignment: &AttemptAssignment,
    workload: &WorkloadConfig,
) -> std::io::Result<LoopOutcome> {
    let report = |operation: &str| {
        client.report_event(
            &assignment.attempt_id,
            &assignment.machine_identity,
            operation,
            &assignment.grant_secret,
        )
    };

    let start = report("start")?;
    if !start.authorized() {
        return Ok(LoopOutcome::Refused {
            operation: "start".to_string(),
            status: start.status,
        });
    }

    // Bounded simulated workload.
    let mut checksum: u64 = 0;
    for i in 0..workload.iterations {
        checksum = checksum.wrapping_add(i);
    }
    let _ = checksum;
    let succeeded = !workload.fail;

    let terminal = if succeeded { "complete" } else { "fail" };
    let finish = report(terminal)?;
    if !finish.authorized() {
        return Ok(LoopOutcome::Refused {
            operation: terminal.to_string(),
            status: finish.status,
        });
    }

    Ok(if succeeded {
        LoopOutcome::Completed
    } else {
        LoopOutcome::WorkloadFailed
    })
}
