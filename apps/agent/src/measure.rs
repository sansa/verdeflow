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

    /// Before the collector reports `start`: waits until the host is quiet
    /// and returns the wait's JSON record (empty when there is no such wait).
    fn wait_quiet(&self, _spec_json: &str) -> Result<String, String> {
        Ok(String::new())
    }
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
        run_stdin(&self.program, &self.args, &self.envs, spec_json)
    }

    /// `python -m verdeflow_collector.quiet` with the same interpreter and
    /// paths, when this is the collector's pipeline; otherwise no wait.
    fn wait_quiet(&self, spec_json: &str) -> Result<String, String> {
        if self.args.last().map(String::as_str) != Some("verdeflow_collector.measure") {
            return Ok(String::new());
        }
        let mut args = self.args.clone();
        *args.last_mut().unwrap() = "verdeflow_collector.quiet".to_string();
        run_stdin(&self.program, &args, &self.envs, spec_json)
    }
}

/// Runs a subprocess with `input` on stdin and returns its stdout; a non-zero
/// exit is an error carrying its stderr.
fn run_stdin(
    program: &str,
    args: &[String],
    envs: &[(String, String)],
    input: &str,
) -> Result<String, String> {
    let mut child = Command::new(program)
        .args(args)
        .envs(envs.iter().map(|(k, v)| (k.as_str(), v.as_str())))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("could not start {}: {e}", program))?;

    // Write the spec and close stdin so the pipeline sees EOF.
    if let Some(mut stdin) = child.stdin.take() {
        stdin
            .write_all(input.as_bytes())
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
