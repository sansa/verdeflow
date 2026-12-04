//! VerdeFlow agent: runs a bounded sample workload (target) or a real local
//! measurement (collector) under its assigned attempt, scoped by an opaque grant
//! and fenced by the attempt's lease.

pub mod agent;
pub mod clock;
pub mod daemon;
pub mod deploy;
pub mod grant;
pub mod host;
pub mod inventory;
pub mod json;
pub mod load;
pub mod measure;
pub mod runner;
pub mod transport;

pub use agent::{AgentError, Assignment, AttemptState, RunReport, TargetAgent, WorkloadConfig};
pub use grant::Grant;
pub use host::HostFacts;
pub use load::{run_http_load, Counts, HttpLoad, HttpRequest, LoadSpec, LoadStats};
pub use measure::{CommandMeasurer, Measurer};
pub use runner::{
    run_attempt, run_load_attempt, run_measured_attempt, run_spec_load_attempt, AttemptAssignment,
    LoadConfig, LoopOutcome, ReadyWait, DEFAULT_HEARTBEAT,
};
pub use transport::{ControlPlaneClient, EventMeta, HttpResponse};
