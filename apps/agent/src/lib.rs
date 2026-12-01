//! VerdeFlow target agent: runs a bounded sample workload under its assigned
//! attempt, scoped by an opaque grant and fenced by the attempt's lease.

pub mod agent;
pub mod grant;
pub mod host;
pub mod runner;
pub mod transport;

pub use agent::{AgentError, Assignment, AttemptState, RunReport, TargetAgent, WorkloadConfig};
pub use grant::Grant;
pub use host::HostFacts;
pub use runner::{run_attempt, AttemptAssignment, LoopOutcome};
pub use transport::{ControlPlaneClient, HttpResponse};
