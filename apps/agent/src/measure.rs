//! Local measurement on the acquisition host (#85). A collector agent hands the
//! control plane's measurement spec to the measure pipeline
//! (`python -m verdeflow_collector.measure`) and gets its JSON output back. The
//! spec and output pass through unparsed, so the crate stays std-only; the
//! control plane validates, seals, and re-analyzes what is uploaded.

use std::io::Write;
use std::process::{Command, Stdio};

/// Runs one measurement for a spec and returns the pipeline's JSON output.
pub trait Measurer {
    fn measure(&self, spec_json: &str) -> Result<String, String>;
}

/// Runs a measurement subprocess: the spec on stdin, JSON on stdout. A non-zero
/// exit is a measurement failure carrying the process's stderr.
#[derive(Clone, Debug)]
pub struct CommandMeasurer {
    pub program: String,
    pub args: Vec<String>,
    pub envs: Vec<(String, String)>,
}

impl CommandMeasurer {
    /// The collector's measure pipeline from a repository checkout:
    /// `<python> -m verdeflow_collector.measure` with the collector and analysis
    /// sources on `PYTHONPATH`.
    pub fn python(python: &str, repo_root: &str) -> Self {
        let root = repo_root.trim_end_matches('/');
        let pythonpath = format!("{root}/apps/collector/src:{root}/apps/analysis/src");
        CommandMeasurer {
            program: python.to_string(),
            args: vec!["-m".to_string(), "verdeflow_collector.measure".to_string()],
            envs: vec![("PYTHONPATH".to_string(), pythonpath)],
        }
    }
}

impl Measurer for CommandMeasurer {
    fn measure(&self, spec_json: &str) -> Result<String, String> {
        let mut child = Command::new(&self.program)
            .args(&self.args)
            .envs(self.envs.iter().map(|(k, v)| (k.as_str(), v.as_str())))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| format!("could not start {}: {e}", self.program))?;

        // Write the spec and close stdin so the pipeline sees EOF.
        if let Some(mut stdin) = child.stdin.take() {
            stdin
                .write_all(spec_json.as_bytes())
                .map_err(|e| format!("could not write spec: {e}"))?;
        }
        let output = child
            .wait_with_output()
            .map_err(|e| format!("measurement did not finish: {e}"))?;

        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
            return Err(format!(
                "measurement exited with {}: {}",
                output
                    .status
                    .code()
                    .map_or("signal".to_string(), |c| c.to_string()),
                stderr
            ));
        }
        let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
        if stdout.is_empty() {
            return Err("measurement produced no output".to_string());
        }
        Ok(stdout)
    }
}
