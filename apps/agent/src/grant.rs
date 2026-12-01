//! The attempt grant a target agent holds. It scopes the agent to one attempt,
//! a set of permitted resources and operations, a fencing token, and an expiry.
//! Secrets are not modelled here; the agent is handed an already-authenticated
//! grant by its enrollment.

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Grant {
    pub machine_identity: String,
    pub attempt_ref: String,
    pub resource_refs: Vec<String>,
    pub operations: Vec<String>,
    pub fencing_token: u64,
    pub expires_at_s: u64,
}

impl Grant {
    pub fn is_expired(&self, now_s: u64) -> bool {
        now_s >= self.expires_at_s
    }

    pub fn permits_operation(&self, operation: &str) -> bool {
        self.operations.iter().any(|op| op == operation)
    }

    pub fn covers_resource(&self, resource: &str) -> bool {
        self.resource_refs.iter().any(|r| r == resource)
    }
}
