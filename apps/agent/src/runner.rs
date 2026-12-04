//! The live attempt loop: drive one attempt against a running control plane,
//! speaking the cross-host coordination protocol (#13/#36):
//!
//! - every report carries the participant's own clock (`source_utc`), the
//!   round-trip time of its previous report (`rtt_s`, bounding the clock
//!   offset), and a stable `command_id` so a retry is a duplicate, not a repeat;
//! - `prepare` acknowledges the attempt; `start` waits (retries) while the
//!   control plane says other participants are not ready or the collector is not
//!   yet acquiring;
//! - the target's `start` and `stop` timestamps define the measured window, or,
//!   with a load generator, the load generator's own `start` and `stop`: it
//!   starts once the target is running, and the target's `stop` waits until the
//!   load has ended;
//! - during long phases a participant sends `heartbeat` reports from a background
//!   thread (each with its own command id), so the control plane's watchdog
//!   notices a silent participant in seconds; heartbeats stop at the first
//!   refusal or transport error, and never decide the outcome.
//!
//! `run_attempt` is the target: prepare, start, run the bounded workload, stop,
//! then complete (or fail). `run_measured_attempt` is the collector (#85):
//! prepare, fetch the spec, start, collect, measure locally, upload (finalize).
//! `run_load_attempt` is the load generator: prepare, start (once the target is
//! running), apply load for its duration, stop, complete.
//! The control plane is the state authority: a refusal (fenced, forbidden, …)
//! at any step aborts the loop without claiming success.

use std::cell::Cell;
use std::sync::{Condvar, Mutex};
use std::time::{Duration, Instant};

use crate::clock::now_utc;
use crate::load::{run_http_load, HttpLoad, LoadSpec};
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
    /// Interval between heartbeats during long phases; None disables them.
    pub heartbeat: Option<Duration>,
}

/// Default heartbeat interval: well inside the control plane's default
/// 30 s heartbeat timeout.
pub const DEFAULT_HEARTBEAT: Duration = Duration::from_secs(5);

impl AttemptAssignment {
    pub fn new(attempt_id: &str, machine_identity: &str, grant_secret: &str) -> Self {
        AttemptAssignment {
            attempt_id: attempt_id.to_string(),
            machine_identity: machine_identity.to_string(),
            grant_secret: grant_secret.to_string(),
            ready: ReadyWait::default(),
            heartbeat: Some(DEFAULT_HEARTBEAT),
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

/// The load generator's phase: how long load is applied, and the HTTP load to
/// send (#26). Without `http` the phase is only timed (an idle baseline: the
/// target runs, nothing loads it).
#[derive(Clone, Debug)]
pub struct LoadConfig {
    pub duration: Duration,
    pub http: Option<HttpLoad>,
}

/// Refusals that mean "not yet": another participant has not acknowledged, the
/// collector is not acquiring, the target is not running (load generator start),
/// or load is still applied (target stop). Retried until the ReadyWait timeout.
const NOT_READY: [&str; 4] = [
    "participants_not_ready",
    "collector_not_acquiring",
    "target_not_running",
    "load_still_applied",
];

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
        self.report_detail(operation, None)
    }

    /// Reports `operation` with a JSON detail object recorded on the event.
    fn report_detail(
        &self,
        operation: &str,
        detail: Option<String>,
    ) -> std::io::Result<HttpResponse> {
        let meta = EventMeta {
            source_utc: Some(now_utc()),
            rtt_s: self.last_rtt.get(),
            command_id: Some(format!("{}:{}", self.role, operation)),
            detail,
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

    /// Runs `phase` while a background thread sends heartbeats every
    /// `assignment.heartbeat`. The thread stops when the phase ends, or at the
    /// first refusal or transport error (e.g. the attempt concluded).
    fn with_heartbeats<T>(&self, phase: impl FnOnce() -> T) -> T {
        let Some(interval) = self.assignment.heartbeat else {
            return phase();
        };
        let done = (Mutex::new(false), Condvar::new());
        // The session itself is not Sync (its rtt cell); the thread borrows only these.
        let (client, assignment, role) = (self.client, self.assignment, self.role);
        std::thread::scope(|scope| {
            scope.spawn(|| {
                let mut sequence = 0u64;
                let mut last_rtt: Option<f64> = None;
                let (lock, signal) = &done;
                loop {
                    // Wait out the interval unless the phase has already ended
                    // (checked first, so a notify sent before waiting is not
                    // lost). The lock is released before reporting.
                    {
                        let mut finished = lock.lock().unwrap();
                        let deadline = Instant::now() + interval;
                        while !*finished {
                            let left = deadline.saturating_duration_since(Instant::now());
                            if left.is_zero() {
                                break;
                            }
                            finished = signal.wait_timeout(finished, left).unwrap().0;
                        }
                        if *finished {
                            return;
                        }
                    }
                    sequence += 1;
                    let meta = EventMeta {
                        source_utc: Some(now_utc()),
                        rtt_s: last_rtt,
                        command_id: Some(format!("{}:heartbeat:{}", role, sequence)),
                        detail: None,
                    };
                    let sent = Instant::now();
                    let response = client.report_with(
                        &assignment.attempt_id,
                        &assignment.machine_identity,
                        "heartbeat",
                        &assignment.grant_secret,
                        &meta,
                    );
                    match response {
                        Ok(r) if r.authorized() => last_rtt = Some(sent.elapsed().as_secs_f64()),
                        _ => return,
                    }
                }
            });
            let result = phase();
            let (lock, signal) = &done;
            *lock.lock().unwrap() = true;
            signal.notify_all();
            result
        })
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

    // The workload, and the wait for any load generator to finish, under heartbeats.
    let (succeeded, stop) = session.with_heartbeats(|| {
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
        (!workload.fail, session.report_when_ready("stop"))
    });
    let stop = stop?;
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
    // Let the host settle before acquisition starts (the other participants
    // wait for the collector's `start`); the wait's record goes with the spec
    // into the measurement, which marks a run on an unsettled host partial.
    let spec_body = match measurer.wait_quiet(&spec.body) {
        Ok(record) if !record.trim().is_empty() => with_quiet_wait(&spec.body, &record),
        _ => spec.body.clone(),
    };
    let start = session.report_when_ready("start")?;
    if !start.authorized() {
        return Ok(Session::refused("start", &start));
    }
    let collect = session.report("collect")?;
    if !collect.authorized() {
        return Ok(Session::refused("collect", &collect));
    }

    let measurement = match session.with_heartbeats(|| measurer.measure(&spec_body)) {
        Ok(output) => output,
        Err(error) => {
            // The reason goes with `fail`, so it shows on the run page rather
            // than only in this host's log.
            let fail = session.report_detail("fail", Some(error_detail(&error)))?;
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

/// The load generator participant: acknowledge, start once the target is
/// running, apply load for its duration (under heartbeats), then stop and
/// complete, reporting the load summary with `complete`. Its own start and
/// stop define the measured window, so the window is exactly the load period.
pub fn run_load_attempt(
    client: &ControlPlaneClient,
    assignment: &AttemptAssignment,
    load: &LoadConfig,
) -> std::io::Result<LoopOutcome> {
    let session = Session::new(client, assignment, "load_generator");

    let prepare = session.report("prepare")?;
    if !prepare.authorized() {
        return Ok(Session::refused("prepare", &prepare));
    }
    let start = session.report_when_ready("start")?;
    if !start.authorized() {
        return Ok(Session::refused("start", &start));
    }
    let detail = session.with_heartbeats(|| match &load.http {
        Some(http) => {
            let stats = run_http_load(http, load.duration);
            Some(stats.to_json(http))
        }
        None => {
            std::thread::sleep(load.duration);
            Some(format!(
                "{{\"kind\":\"idle\",\"duration_s\":{:.3}}}",
                load.duration.as_secs_f64()
            ))
        }
    });
    let stop = session.report("stop")?;
    if !stop.authorized() {
        return Ok(Session::refused("stop", &stop));
    }
    let complete = session.report_detail("complete", detail)?;
    if !complete.authorized() {
        return Ok(Session::refused("complete", &complete));
    }
    Ok(LoopOutcome::Completed)
}

/// The load generator driven by the manifest (#26): fetches its load spec from
/// the control plane, acknowledges, waits for the target to run, applies the
/// untimed warm-up (`warmup`), then starts the measured window, applies the
/// mix (or, for an idle baseline, nothing) for the window, stops, and completes
/// with the load summary. Heartbeats cover the warm-up and the window.
pub fn run_spec_load_attempt(
    client: &ControlPlaneClient,
    assignment: &AttemptAssignment,
) -> std::io::Result<LoopOutcome> {
    let response = client.load_spec(
        &assignment.attempt_id,
        &assignment.machine_identity,
        &assignment.grant_secret,
    )?;
    if !response.authorized() {
        return Ok(Session::refused("load_spec", &response));
    }
    let spec = match LoadSpec::parse(&response.body) {
        Ok(spec) => spec,
        Err(error) => {
            return Ok(LoopOutcome::MeasurementFailed {
                error: format!("unusable load spec: {error}"),
            })
        }
    };

    let session = Session::new(client, assignment, "load_generator");
    let prepare = session.report("prepare")?;
    if !prepare.authorized() {
        return Ok(Session::refused("prepare", &prepare));
    }
    let warmup = session.report_when_ready("warmup")?;
    if !warmup.authorized() {
        return Ok(Session::refused("warmup", &warmup));
    }

    let (start, detail) = session.with_heartbeats(|| {
        if !spec.idle && !spec.warmup.is_zero() {
            run_http_load(&spec.http, spec.warmup); // untimed: excluded from the window
        } else {
            std::thread::sleep(spec.warmup);
        }
        let start = session.report_when_ready("start");
        if !matches!(&start, Ok(r) if r.authorized()) {
            return (start, None);
        }
        let detail = if spec.idle {
            std::thread::sleep(spec.duration);
            format!(
                "{{\"kind\":\"idle\",\"duration_s\":{:.3}}}",
                spec.duration.as_secs_f64()
            )
        } else {
            run_http_load(&spec.http, spec.duration).to_json(&spec.http)
        };
        (start, Some(detail))
    });
    let start = start?;
    if !start.authorized() {
        return Ok(Session::refused("start", &start));
    }
    let stop = session.report("stop")?;
    if !stop.authorized() {
        return Ok(Session::refused("stop", &stop));
    }
    let complete = session.report_detail("complete", detail)?;
    if !complete.authorized() {
        return Ok(Session::refused("complete", &complete));
    }
    Ok(LoopOutcome::Completed)
}

/// The spec with the quiet-start record added as `quiet_wait`; unchanged if
/// either document is not a JSON object.
pub fn with_quiet_wait(spec: &str, record: &str) -> String {
    use crate::json::Json;
    match (Json::parse(spec), Json::parse(record)) {
        (Ok(Json::Obj(mut pairs)), Ok(record @ Json::Obj(_))) => {
            pairs.retain(|(k, _)| k != "quiet_wait");
            pairs.push(("quiet_wait".to_string(), record));
            Json::Obj(pairs).dump()
        }
        _ => spec.to_string(),
    }
}

/// A `fail` detail: `{"error": "..."}`, bounded so it fits the event's detail
/// limit.
pub fn error_detail(error: &str) -> String {
    let mut text: String = error.chars().take(600).collect();
    if text.len() < error.len() {
        text.push('…');
    }
    crate::json::Json::obj(vec![("error", crate::json::Json::Str(text))]).dump()
}

#[cfg(test)]
mod error_detail_tests {
    #[test]
    fn the_quiet_record_is_added_to_the_spec() {
        let spec = super::with_quiet_wait(
            r#"{"source":"pi5_pmic","window_s":60}"#,
            r#"{"quiet":true,"waited_s":4.1}"#,
        );
        let doc = crate::json::Json::parse(&spec).unwrap();
        assert_eq!(doc.get("source").unwrap().as_str(), Some("pi5_pmic"));
        assert_eq!(
            doc.get("quiet_wait")
                .unwrap()
                .get("waited_s")
                .unwrap()
                .as_f64(),
            Some(4.1)
        );
        assert_eq!(super::with_quiet_wait("not json", "{}"), "not json");
    }

    #[test]
    fn a_failure_reason_is_bounded_json() {
        let detail = super::error_detail("powerjoular: version `GLIBC_2.38' not found \"x\"");
        let doc = crate::json::Json::parse(&detail).unwrap();
        assert!(doc
            .get("error")
            .unwrap()
            .as_str()
            .unwrap()
            .contains("GLIBC_2.38"));
        let long = super::error_detail(&"x".repeat(5000));
        assert!(long.len() < 700);
    }
}
