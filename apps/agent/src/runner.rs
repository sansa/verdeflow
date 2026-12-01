//! The live attempt loop: drive one attempt against a running control plane,
//! speaking the cross-host coordination protocol (#13/#36):
//!
//! - every report carries the participant's own clock (`source_utc`), the
//!   round-trip time of its previous report (`rtt_s`, bounding the clock
//!   offset), and a stable `command_id` so a retry is a duplicate, not a repeat;
//! - `prepare` acknowledges the attempt; `start` waits (retries) while the
//!   control plane says other participants are not ready or the collector is not
//!   yet acquiring;
//! - the target's `start` and `stop` timestamps define the measured window.
//!
//! `run_attempt` is the target: prepare, start, run the bounded workload, stop,
//! then complete (or fail). `run_measured_attempt` is the collector (#85):
//! prepare, fetch the spec, start, collect, measure locally, upload (finalize).
//! The control plane is the state authority: a refusal (fenced, forbidden, …)
//! at any step aborts the loop without claiming success.

use std::cell::Cell;
use std::time::{Duration, Instant};

use crate::clock::now_utc;
use crate::measure::Measurer;
use crate::transport::{ControlPlaneClient, EventMeta, HttpResponse};
use crate::WorkloadConfig;

/// How long `start` waits for the other participants, and how often it retries.
#[derive(Clone, Copy, Debug)]
pub struct ReadyWait {
    pub timeout: Duration,
    pub poll: Duration,
}

impl Default for ReadyWait {
    fn default() -> Self {
        ReadyWait {
            timeout: Duration::from_secs(60),
            poll: Duration::from_millis(500),
        }
    }
}

#[derive(Clone, Debug)]
pub struct AttemptAssignment {
    pub attempt_id: String,
    pub machine_identity: String,
    pub grant_secret: String,
    pub ready: ReadyWait,
}

impl AttemptAssignment {
    pub fn new(attempt_id: &str, machine_identity: &str, grant_secret: &str) -> Self {
        AttemptAssignment {
            attempt_id: attempt_id.to_string(),
            machine_identity: machine_identity.to_string(),
            grant_secret: grant_secret.to_string(),
            ready: ReadyWait::default(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LoopOutcome {
    /// Workload succeeded and `complete` was authorized.
    Completed,
    /// Workload failed and `fail` was authorized.
    WorkloadFailed,
    /// The measurement was uploaded and the control plane finalized it; `response`
    /// is its result summary.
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

/// Refusals that mean "not yet": another participant has not acknowledged, or
/// the collector is not acquiring. Retried until the ReadyWait timeout.
const NOT_READY: [&str; 2] = ["participants_not_ready", "collector_not_acquiring"];

/// One participant's reporting session: stamps reports with its clock and the
/// previous round-trip time.
struct Session<'a> {
    client: &'a ControlPlaneClient,
    assignment: &'a AttemptAssignment,
    role: &'a str,
    last_rtt: Cell<Option<f64>>,
}

impl<'a> Session<'a> {
    fn new(
        client: &'a ControlPlaneClient,
        assignment: &'a AttemptAssignment,
        role: &'a str,
    ) -> Self {
        Session {
            client,
            assignment,
            role,
            last_rtt: Cell::new(None),
        }
    }

    fn report(&self, operation: &str) -> std::io::Result<HttpResponse> {
        let meta = EventMeta {
            source_utc: Some(now_utc()),
            rtt_s: self.last_rtt.get(),
            command_id: Some(format!("{}:{}", self.role, operation)),
        };
        let sent = Instant::now();
        let response = self.client.report_with(
            &self.assignment.attempt_id,
            &self.assignment.machine_identity,
            operation,
            &self.assignment.grant_secret,
            &meta,
        )?;
        self.last_rtt.set(Some(sent.elapsed().as_secs_f64()));
        Ok(response)
    }

    /// Reports `operation`, retrying while the control plane says the other
    /// participants are not ready, until the ReadyWait timeout.
    fn report_when_ready(&self, operation: &str) -> std::io::Result<HttpResponse> {
        let deadline = Instant::now() + self.assignment.ready.timeout;
        loop {
            let response = self.report(operation)?;
            let not_ready =
                response.status == 409 && NOT_READY.iter().any(|e| response.body.contains(e));
            if !not_ready || Instant::now() >= deadline {
                return Ok(response);
            }
            std::thread::sleep(self.assignment.ready.poll);
        }
    }

    fn refused(operation: &str, response: &HttpResponse) -> LoopOutcome {
        LoopOutcome::Refused {
            operation: operation.to_string(),
            status: response.status,
        }
    }
}

/// The target participant: prepare, start (when the collector is acquiring), run
/// the bounded workload, stop (the window's end), then complete or fail.
pub fn run_attempt(
    client: &ControlPlaneClient,
    assignment: &AttemptAssignment,
    workload: &WorkloadConfig,
) -> std::io::Result<LoopOutcome> {
    let session = Session::new(client, assignment, "target");

    let prepare = session.report("prepare")?;
    if !prepare.authorized() {
        return Ok(Session::refused("prepare", &prepare));
    }
    let start = session.report_when_ready("start")?;
    if !start.authorized() {
        return Ok(Session::refused("start", &start));
    }

    // Bounded simulated workload, optionally kept busy for busy_s seconds.
    let began = Instant::now();
    let mut checksum: u64 = 0;
    loop {
        for i in 0..workload.iterations {
            checksum = checksum.wrapping_add(i);
        }
        if began.elapsed().as_secs_f64() >= workload.busy_s {
            break;
        }
    }
    std::hint::black_box(checksum);
    let succeeded = !workload.fail;

    let stop = session.report("stop")?;
    if !stop.authorized() {
        return Ok(Session::refused("stop", &stop));
    }
    let terminal = if succeeded { "complete" } else { "fail" };
    let finish = session.report(terminal)?;
    if !finish.authorized() {
        return Ok(Session::refused(terminal, &finish));
    }

    Ok(if succeeded {
        LoopOutcome::Completed
    } else {
        LoopOutcome::WorkloadFailed
    })
}

/// The collector participant: acknowledge, fetch the spec, start (once every
/// participant has acknowledged), report a `collect` heartbeat, run the
/// measurement, and upload it so the control plane seals, re-analyzes over the
/// coordinated window, and finalizes. A failed measurement reports `fail`; a
/// refusal at any step claims no success.
pub fn run_measured_attempt(
    client: &ControlPlaneClient,
    assignment: &AttemptAssignment,
    measurer: &dyn Measurer,
) -> std::io::Result<LoopOutcome> {
    let session = Session::new(client, assignment, "collector");

    let prepare = session.report("prepare")?;
    if !prepare.authorized() {
        return Ok(Session::refused("prepare", &prepare));
    }
    let spec = client.measurement_spec(
        &assignment.attempt_id,
        &assignment.machine_identity,
        &assignment.grant_secret,
    )?;
    if !spec.authorized() {
        return Ok(Session::refused("prepare", &spec));
    }
    let start = session.report_when_ready("start")?;
    if !start.authorized() {
        return Ok(Session::refused("start", &start));
    }
    let collect = session.report("collect")?;
    if !collect.authorized() {
        return Ok(Session::refused("collect", &collect));
    }

    let measurement = match measurer.measure(&spec.body) {
        Ok(output) => output,
        Err(error) => {
            let fail = session.report("fail")?;
            if !fail.authorized() {
                return Ok(Session::refused("fail", &fail));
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
        return Ok(Session::refused("finalize", &upload));
    }
    Ok(LoopOutcome::Measured {
        response: upload.body,
    })
}
