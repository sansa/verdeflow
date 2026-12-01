//! The live attempt loop: drive one attempt against a running control plane.
//! `run_attempt` reports `start`, runs the bounded simulated workload, then
//! reports `complete` (or `fail`). `run_measured_attempt` is the collector's real
//! measurement (#85): fetch the spec (`prepare`), `start`, `collect`, run the
//! measure pipeline locally, and upload it (`finalize`). Every step goes over the
//! HTTP transport to the grant-authorized agent endpoints. The control plane is
//! the state authority: a refusal (fenced, forbidden, …) at any step aborts the
//! loop without claiming success.

use crate::measure::Measurer;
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
    /// The measurement was uploaded and the control plane finalized the
    /// attempt; `response` is its result summary.
    Measured { response: String },
    /// The local measurement failed and `fail` was authorized.
    MeasurementFailed { error: String },
    /// The control plane refused an operation; no success is claimed.
    Refused { operation: String, status: u16 },
}

impl LoopOutcome {
    pub fn is_success(&self) -> bool {
        matches!(self, LoopOutcome::Completed | LoopOutcome::Measured { .. })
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

/// Drives a collector attempt that measures for real on this host: fetch the
/// spec, report `start` and a `collect` heartbeat, run the measurement, then
/// upload it so the control plane seals, re-analyzes, and finalizes. A failed
/// measurement reports `fail`; a refusal at any step claims no success.
pub fn run_measured_attempt(
    client: &ControlPlaneClient,
    assignment: &AttemptAssignment,
    measurer: &dyn Measurer,
) -> std::io::Result<LoopOutcome> {
    let refused = |operation: &str, status: u16| LoopOutcome::Refused {
        operation: operation.to_string(),
        status,
    };
    let report = |operation: &str| {
        client.report_event(
            &assignment.attempt_id,
            &assignment.machine_identity,
            operation,
            &assignment.grant_secret,
        )
    };

    let spec = client.measurement_spec(
        &assignment.attempt_id,
        &assignment.machine_identity,
        &assignment.grant_secret,
    )?;
    if !spec.authorized() {
        return Ok(refused("prepare", spec.status));
    }

    for operation in ["start", "collect"] {
        let response = report(operation)?;
        if !response.authorized() {
            return Ok(refused(operation, response.status));
        }
    }

    let measurement = match measurer.measure(&spec.body) {
        Ok(output) => output,
        Err(error) => {
            let fail = report("fail")?;
            if !fail.authorized() {
                return Ok(refused("fail", fail.status));
            }
            return Ok(LoopOutcome::MeasurementFailed { error });
        }
    };

    let upload = client.submit_measurement(
        &assignment.attempt_id,
        &assignment.machine_identity,
        &measurement,
        &assignment.grant_secret,
    )?;
    if !upload.authorized() {
        return Ok(refused("finalize", upload.status));
    }
    Ok(LoopOutcome::Measured {
        response: upload.body,
    })
}
