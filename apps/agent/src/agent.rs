//! The target agent: it enrolls under a grant, accepts only its assigned
//! attempt and declared resources, drives a bounded simulated workload through
//! idempotent lifecycle events, and refuses to report success once the attempt
//! is cancelled, the grant is fenced by a newer lease, or the grant has expired.

use std::collections::HashSet;

use crate::grant::Grant;
use crate::host::HostFacts;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AttemptState {
    Enrolled,
    Accepted,
    Running,
    Stopped,
    Completed,
    Failed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AgentError {
    WrongMachine,
    WrongAttempt,
    ResourceNotGranted,
    OperationNotPermitted,
    Expired,
    Cancelled,
    Stale,
    InvalidTransition,
    WorkloadFailed,
    NoReport,
}

#[derive(Clone, Debug)]
pub struct Assignment {
    pub attempt_ref: String,
    pub target_resources: Vec<String>,
}

#[derive(Clone, Debug)]
pub struct WorkloadConfig {
    pub version: String,
    pub iterations: u64,
    pub fail: bool,
    /// Keep the CPU busy for at least this many seconds (0 = just the iterations),
    /// so the measured window spans real work.
    pub busy_s: f64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RunReport {
    pub workload_version: String,
    pub started_at_s: u64,
    pub ended_at_s: u64,
    pub host: HostFacts,
    pub exit_status: i32,
    pub work_checksum: u64,
}

#[derive(Debug)]
pub struct TargetAgent {
    machine_identity: String,
    grant: Grant,
    state: AttemptState,
    cancelled: bool,
    started_at_s: Option<u64>,
    report: Option<RunReport>,
    processed: HashSet<String>,
}

impl TargetAgent {
    /// Registers the agent's identity under a grant. The grant must be for this
    /// machine.
    pub fn enroll(machine_identity: &str, grant: Grant) -> Result<Self, AgentError> {
        if machine_identity != grant.machine_identity {
            return Err(AgentError::WrongMachine);
        }
        Ok(TargetAgent {
            machine_identity: machine_identity.to_string(),
            grant,
            state: AttemptState::Enrolled,
            cancelled: false,
            started_at_s: None,
            report: None,
            processed: HashSet::new(),
        })
    }

    pub fn state(&self) -> AttemptState {
        self.state
    }

    pub fn machine_identity(&self) -> &str {
        &self.machine_identity
    }

    /// Accepts an assignment only if it is this grant's attempt and every target
    /// resource is within the grant.
    pub fn accept(&mut self, assignment: &Assignment, now_s: u64) -> Result<(), AgentError> {
        if self.grant.is_expired(now_s) {
            return Err(AgentError::Expired);
        }
        if assignment.attempt_ref != self.grant.attempt_ref {
            return Err(AgentError::WrongAttempt);
        }
        for resource in &assignment.target_resources {
            if !self.grant.covers_resource(resource) {
                return Err(AgentError::ResourceNotGranted);
            }
        }
        self.state = AttemptState::Accepted;
        Ok(())
    }

    pub fn start(&mut self, command_id: &str, now_s: u64) -> Result<(), AgentError> {
        self.guard("start", now_s)?;
        if self.processed.contains(command_id) {
            return Ok(()); // idempotent replay of the same command
        }
        if self.state != AttemptState::Accepted {
            return Err(AgentError::InvalidTransition);
        }
        self.state = AttemptState::Running;
        self.started_at_s = Some(now_s);
        self.processed.insert(command_id.to_string());
        Ok(())
    }

    pub fn progress(&mut self, command_id: &str, now_s: u64) -> Result<(), AgentError> {
        self.guard("progress", now_s)?;
        if self.processed.contains(command_id) {
            return Ok(());
        }
        if self.state != AttemptState::Running {
            return Err(AgentError::InvalidTransition);
        }
        self.processed.insert(command_id.to_string());
        Ok(())
    }

    /// Runs the bounded simulated workload and records the report (version,
    /// timing boundaries, host facts, exit status).
    pub fn run_workload(&mut self, config: &WorkloadConfig, now_s: u64) -> Result<(), AgentError> {
        self.guard("start", now_s)?;
        if self.state != AttemptState::Running {
            return Err(AgentError::InvalidTransition);
        }
        let mut checksum: u64 = 0;
        for i in 0..config.iterations {
            checksum = checksum.wrapping_add(i);
        }
        self.report = Some(RunReport {
            workload_version: config.version.clone(),
            started_at_s: self.started_at_s.unwrap_or(now_s),
            ended_at_s: now_s,
            host: HostFacts::capture(),
            exit_status: if config.fail { 1 } else { 0 },
            work_checksum: checksum,
        });
        Ok(())
    }

    pub fn stop(&mut self, command_id: &str, now_s: u64) -> Result<(), AgentError> {
        self.guard("stop", now_s)?;
        if self.processed.contains(command_id) {
            return Ok(());
        }
        if self.state != AttemptState::Running {
            return Err(AgentError::InvalidTransition);
        }
        self.state = AttemptState::Stopped;
        self.processed.insert(command_id.to_string());
        Ok(())
    }

    pub fn fail(&mut self, command_id: &str) -> Result<(), AgentError> {
        if self.processed.contains(command_id) {
            return Ok(());
        }
        self.state = AttemptState::Failed;
        self.processed.insert(command_id.to_string());
        Ok(())
    }

    /// The control plane cancels the attempt.
    pub fn cancel(&mut self) {
        self.cancelled = true;
    }

    /// Reports completion. Refused when the attempt was cancelled, the grant is
    /// fenced by a newer lease (a higher current fencing token), the grant has
    /// expired, or the workload did not exit cleanly. On refusal the attempt is
    /// marked failed and no success is reported.
    pub fn report_completion(
        &mut self,
        current_fencing_token: u64,
        now_s: u64,
    ) -> Result<&RunReport, AgentError> {
        if self.cancelled {
            self.state = AttemptState::Failed;
            return Err(AgentError::Cancelled);
        }
        if current_fencing_token > self.grant.fencing_token {
            self.state = AttemptState::Failed;
            return Err(AgentError::Stale);
        }
        if self.grant.is_expired(now_s) {
            self.state = AttemptState::Failed;
            return Err(AgentError::Expired);
        }
        match self.report.as_ref().map(|r| r.exit_status) {
            None => Err(AgentError::NoReport),
            Some(code) if code != 0 => {
                self.state = AttemptState::Failed;
                Err(AgentError::WorkloadFailed)
            }
            _ => {
                self.state = AttemptState::Completed;
                Ok(self.report.as_ref().unwrap())
            }
        }
    }

    fn guard(&self, operation: &str, now_s: u64) -> Result<(), AgentError> {
        if self.cancelled {
            return Err(AgentError::Cancelled);
        }
        if self.grant.is_expired(now_s) {
            return Err(AgentError::Expired);
        }
        if !self.grant.permits_operation(operation) {
            return Err(AgentError::OperationNotPermitted);
        }
        Ok(())
    }
}
