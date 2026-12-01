//! Host facts captured for a run's provenance. Only what the agent can read
//! locally is reported; anything unknown stays empty rather than fabricated.

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostFacts {
    pub arch: String,
    pub os: String,
    pub family: String,
}

impl HostFacts {
    /// Capture the facts of the host the agent runs on.
    pub fn capture() -> Self {
        HostFacts {
            arch: std::env::consts::ARCH.to_string(),
            os: std::env::consts::OS.to_string(),
            family: std::env::consts::FAMILY.to_string(),
        }
    }
}
