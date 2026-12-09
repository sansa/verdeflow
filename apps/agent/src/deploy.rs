//! Deploying the software under test on this machine (#65). The control plane
//! hands the device agent a deployment on its heartbeat: a docker compose
//! document whose images are pinned by digest, the registry logins needed to
//! pull them, and a readiness probe. The agent:
//!
//! 1. reports `deploying`;
//! 2. writes the compose file to its state directory;
//! 3. logs in to each registry with a throwaway docker config (the token goes
//!    on stdin, never argv), pulls, and deletes that config, so no token stays
//!    on the machine;
//! 4. removes the previous stack with its volumes (`docker compose down
//!    --volumes --remove-orphans`), so every deployment starts from a clean
//!    database rather than one left by an earlier series, then starts the new
//!    one (`docker compose up -d --remove-orphans`);
//! 5. waits for the readiness probe (HTTP status or TCP connect);
//! 6. reports `ready`, or `failed` with the reason and a log tail.

use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::json::Json;

/// One deployment as the heartbeat reply hands it over.
#[derive(Clone, Debug, PartialEq)]
pub struct Deployment {
    pub id: String,
    pub project_name: String,
    pub compose: Json,
    pub readiness: Option<Readiness>,
    pub logins: Vec<Login>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Login {
    pub registry: String,
    pub username: String,
    pub token: String,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Probe {
    Http { path: String, status: u16 },
    Tcp,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Readiness {
    pub probe: Probe,
    pub port: u16,
    pub timeout: Duration,
    pub interval: Duration,
}

impl Deployment {
    pub fn parse(item: &Json) -> Result<Deployment, String> {
        let text = |k: &str| item.get(k).and_then(Json::as_str).map(str::to_string);
        let id = text("id").ok_or("a deployment has no id")?;
        let project_name = text("project_name").unwrap_or_else(|| "verdeflow".to_string());
        if !project_name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        {
            return Err(format!("unsafe compose project name {project_name}"));
        }
        let compose = item
            .get("compose")
            .filter(|c| matches!(c, Json::Obj(_)))
            .cloned()
            .ok_or("a deployment has no compose document")?;
        let readiness = match item.get("readiness") {
            Some(r @ Json::Obj(_)) => Some(Readiness::parse(r)?),
            _ => None,
        };
        let mut logins = Vec::new();
        for login in item.get("logins").and_then(Json::as_array).unwrap_or(&[]) {
            let field = |k: &str| login.get(k).and_then(Json::as_str).map(str::to_string);
            match (field("registry"), field("username"), field("token")) {
                (Some(registry), Some(username), Some(token)) => logins.push(Login {
                    registry,
                    username,
                    token,
                }),
                _ => return Err("a registry login is incomplete".to_string()),
            }
        }
        Ok(Deployment {
            id,
            project_name,
            compose,
            readiness,
            logins,
        })
    }
}

impl Readiness {
    fn parse(r: &Json) -> Result<Readiness, String> {
        let port = r
            .get("port")
            .and_then(Json::as_f64)
            .filter(|p| *p >= 1.0 && *p <= 65535.0)
            .ok_or("the readiness probe has no port")? as u16;
        let secs = |k: &str, default: f64| {
            Duration::from_secs_f64(
                r.get(k)
                    .and_then(Json::as_f64)
                    .filter(|s| *s > 0.0)
                    .unwrap_or(default),
            )
        };
        let probe = match r.get("kind").and_then(Json::as_str) {
            Some("http") => Probe::Http {
                path: r
                    .get("path")
                    .and_then(Json::as_str)
                    .unwrap_or("/")
                    .to_string(),
                status: r.get("status").and_then(Json::as_f64).unwrap_or(200.0) as u16,
            },
            Some("tcp") | None => Probe::Tcp,
            Some(other) => return Err(format!("readiness kind {other} is not supported here")),
        };
        Ok(Readiness {
            probe,
            port,
            timeout: secs("timeout_s", 180.0),
            interval: secs("interval_s", 2.0),
        })
    }
}

/// How the deployment runs commands; tests substitute a recorder.
pub trait Runner {
    /// Runs `program args` (with `stdin` if given); Ok(stdout) on exit 0,
    /// Err(stderr) otherwise.
    fn run(&self, program: &str, args: &[String], stdin: Option<&str>) -> Result<String, String>;
    /// Whether the readiness probe passes now.
    fn probe(&self, readiness: &Readiness) -> bool;
}

pub struct SystemRunner;

impl Runner for SystemRunner {
    fn run(&self, program: &str, args: &[String], stdin: Option<&str>) -> Result<String, String> {
        let mut child = Command::new(program)
            .args(args)
            .stdin(if stdin.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| format!("could not start {program}: {e}"))?;
        if let (Some(input), Some(mut pipe)) = (stdin, child.stdin.take()) {
            pipe.write_all(input.as_bytes())
                .map_err(|e| format!("could not write to {program}: {e}"))?;
        }
        let out = child
            .wait_with_output()
            .map_err(|e| format!("{program} did not finish: {e}"))?;
        let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
        let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
        if out.status.success() {
            Ok(stdout)
        } else {
            Err(if stderr.is_empty() { stdout } else { stderr })
        }
    }

    fn probe(&self, r: &Readiness) -> bool {
        let addr = SocketAddr::from(([127, 0, 0, 1], r.port));
        let Ok(mut stream) = TcpStream::connect_timeout(&addr, Duration::from_secs(2)) else {
            return false;
        };
        match &r.probe {
            Probe::Tcp => true,
            Probe::Http { path, status } => {
                let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
                let request = format!(
                    "GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nConnection: close\r\n\r\n",
                    r.port
                );
                if stream.write_all(request.as_bytes()).is_err() {
                    return false;
                }
                let mut head = [0u8; 64];
                let n = stream.read(&mut head).unwrap_or(0);
                http_status(&String::from_utf8_lossy(&head[..n])) == Some(*status)
            }
        }
    }
}

/// The status code of an HTTP response's first line.
pub fn http_status(head: &str) -> Option<u16> {
    head.lines().next()?.split_whitespace().nth(1)?.parse().ok()
}

/// Where this machine keeps its deployments' compose files.
pub fn state_dir() -> PathBuf {
    let base = std::env::var("XDG_STATE_HOME")
        .map(PathBuf::from)
        .or_else(|_| std::env::var("HOME").map(|h| Path::new(&h).join(".local/state")))
        .unwrap_or_else(|_| PathBuf::from("/tmp"));
    base.join("verdeflow").join("deploy")
}

/// Outcome of a deployment: Ok(report) when ready, Err((reason, report)) otherwise.
pub type Outcome = Result<Json, (String, Json)>;

/// Carries out a deployment in `dir`, reporting progress through `report`.
pub fn deploy(d: &Deployment, dir: &Path, runner: &dyn Runner) -> Outcome {
    let project = dir.join(&d.project_name);
    let compose_file = project.join("compose.json");
    let fail = |reason: String| Err((reason, Json::obj(vec![])));
    if let Err(e) = std::fs::create_dir_all(&project) {
        return fail(format!("cannot create {}: {e}", project.display()));
    }
    if let Err(e) = std::fs::write(&compose_file, d.compose.dump()) {
        return fail(format!("cannot write {}: {e}", compose_file.display()));
    }
    let file = compose_file.display().to_string();
    let compose = |extra: &[&str]| -> Vec<String> {
        let mut args: Vec<String> = vec![
            "compose".into(),
            "-p".into(),
            d.project_name.clone(),
            "-f".into(),
            file.clone(),
        ];
        args.extend(extra.iter().map(|s| s.to_string()));
        args
    };

    // Pull with a throwaway docker config holding the logins; delete it after.
    let config = project.join(format!(".docker-{}", d.id));
    let _ = std::fs::create_dir_all(&config);
    restrict(&config);
    let config_arg = config.display().to_string();
    // A throwaway config also drops the user's docker context (e.g. Docker
    // Desktop's), so name the daemon endpoint the normal config uses.
    let endpoint = runner
        .run(
            "docker",
            &[
                "context".into(),
                "inspect".into(),
                "--format".into(),
                "{{.Endpoints.docker.Host}}".into(),
            ],
            None,
        )
        .ok()
        .map(|h| h.trim().to_string())
        .filter(|h| !h.is_empty());
    let mut base = vec!["--config".to_string(), config_arg.clone()];
    if let Some(host) = &endpoint {
        base.extend(["--host".to_string(), host.clone()]);
    }
    let pulled = (|| {
        for login in &d.logins {
            runner
                .run(
                    "docker",
                    &[
                        base.clone(),
                        vec![
                            "login".into(),
                            login.registry.clone(),
                            "-u".into(),
                            login.username.clone(),
                            "--password-stdin".into(),
                        ],
                    ]
                    .concat(),
                    Some(&login.token),
                )
                .map_err(|e| format!("login to {} failed: {e}", login.registry))?;
        }
        let mut args = base.clone();
        args.extend(compose(&["pull", "--quiet"]));
        runner
            .run("docker", &args, None)
            .map_err(|e| format!("pull failed: {e}"))
    })();
    let _ = std::fs::remove_dir_all(&config);
    if let Err(reason) = pulled {
        return fail(reason);
    }

    // A clean start: containers and volumes of the previous deployment would
    // otherwise be reused (a database already seeded, so the app's own seeding
    // fails or measures a different state). Nothing to remove is not an error.
    let _ = runner.run(
        "docker",
        &compose(&["down", "--volumes", "--remove-orphans"]),
        None,
    );
    if let Err(e) = runner.run("docker", &compose(&["up", "-d", "--remove-orphans"]), None) {
        let logs = runner
            .run("docker", &compose(&["logs", "--tail", "40"]), None)
            .unwrap_or_default();
        return Err((format!("start failed: {e}"), log_report(&logs)));
    }

    let ps = runner
        .run("docker", &compose(&["ps", "--format", "json"]), None)
        .unwrap_or_default();
    if let Some(r) = &d.readiness {
        let started = Instant::now();
        loop {
            if runner.probe(r) {
                break;
            }
            if started.elapsed() >= r.timeout {
                let logs = runner
                    .run("docker", &compose(&["logs", "--tail", "40"]), None)
                    .unwrap_or_default();
                return Err((
                    format!(
                        "not ready after {:.0} s (readiness probe on port {})",
                        r.timeout.as_secs_f64(),
                        r.port
                    ),
                    log_report(&logs),
                ));
            }
            std::thread::sleep(r.interval);
        }
    }
    Ok(Json::obj(vec![
        ("containers", Json::Str(truncate(&ps, 3000))),
        ("compose_file", Json::Str(file)),
    ]))
}

fn log_report(logs: &str) -> Json {
    Json::obj(vec![("logs", Json::Str(truncate(logs, 4000)))])
}

fn truncate(text: &str, max: usize) -> String {
    if text.len() <= max {
        return text.to_string();
    }
    let mut cut = text.len() - max;
    while !text.is_char_boundary(cut) {
        cut += 1;
    }
    format!("…{}", &text[cut..])
}

#[cfg(unix)]
fn restrict(path: &Path) {
    use std::os::unix::fs::PermissionsExt;
    let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o700));
}

#[cfg(not(unix))]
fn restrict(_path: &Path) {}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;

    struct Recorder {
        calls: RefCell<Vec<(String, Option<String>)>>,
        fail_on: Option<&'static str>,
        ready_after: RefCell<u32>,
    }

    impl Runner for Recorder {
        fn run(
            &self,
            program: &str,
            args: &[String],
            stdin: Option<&str>,
        ) -> Result<String, String> {
            let line = format!("{program} {}", args.join(" "));
            self.calls
                .borrow_mut()
                .push((line.clone(), stdin.map(str::to_string)));
            match self.fail_on {
                Some(word) if line.contains(word) => Err(format!("{word} broke")),
                _ => Ok(String::new()),
            }
        }
        fn probe(&self, _r: &Readiness) -> bool {
            let mut left = self.ready_after.borrow_mut();
            if *left == 0 {
                return true;
            }
            *left -= 1;
            false
        }
    }

    fn recorder(fail_on: Option<&'static str>, ready_after: u32) -> Recorder {
        Recorder {
            calls: RefCell::new(vec![]),
            fail_on,
            ready_after: RefCell::new(ready_after),
        }
    }

    fn deployment() -> Deployment {
        Deployment::parse(
            &Json::parse(
                r#"{"id":"d-1","project_name":"verdeflow",
                "compose":{"name":"verdeflow","services":{"app":{"image":"ghcr.io/sansa/app@sha256:aa"}}},
                "readiness":{"kind":"http","port":9966,"path":"/health","interval_s":0.01,"timeout_s":5},
                "logins":[{"registry":"ghcr.io","username":"sansa","token":"ghp_secret"}]}"#,
            )
            .unwrap(),
        )
        .unwrap()
    }

    fn tmp() -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "vf-deploy-test-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        dir
    }

    #[test]
    fn a_deployment_logs_in_with_the_token_on_stdin_pulls_starts_and_waits_until_ready() {
        let dir = tmp();
        let runner = recorder(None, 2);
        let report = deploy(&deployment(), &dir, &runner).unwrap();
        let calls = runner.calls.borrow();
        assert!(calls[0].0.contains("context inspect"));
        assert!(calls[1]
            .0
            .contains("login ghcr.io -u sansa --password-stdin"));
        assert_eq!(calls[1].1.as_deref(), Some("ghp_secret"));
        assert!(
            calls.iter().all(|(line, _)| !line.contains("ghp_secret")),
            "never in argv"
        );
        assert!(
            calls[2].0.contains("compose -p verdeflow -f") && calls[2].0.ends_with("pull --quiet")
        );
        assert!(
            calls[3].0.ends_with("down --volumes --remove-orphans"),
            "the previous stack and its data are removed first"
        );
        assert!(calls[4].0.ends_with("up -d --remove-orphans"));
        assert!(!calls[4].0.contains("--config"), "starting needs no login");
        let written = std::fs::read_to_string(dir.join("verdeflow/compose.json")).unwrap();
        assert!(written.contains("ghcr.io/sansa/app@sha256:aa"));
        assert!(
            !dir.join("verdeflow/.docker-d-1").exists(),
            "the login config is deleted"
        );
        assert!(report.get("compose_file").is_some());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_failed_pull_reports_why_and_still_deletes_the_login() {
        let dir = tmp();
        let runner = recorder(Some("pull"), 0);
        let (reason, _) = deploy(&deployment(), &dir, &runner).unwrap_err();
        assert_eq!(reason, "pull failed: pull broke");
        assert!(!dir.join("verdeflow/.docker-d-1").exists());
        assert!(!runner
            .calls
            .borrow()
            .iter()
            .any(|(l, _)| l.contains(" up ")));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_app_that_never_becomes_ready_fails_with_its_logs() {
        let dir = tmp();
        let mut d = deployment();
        d.readiness.as_mut().unwrap().timeout = Duration::from_millis(30);
        let runner = recorder(None, u32::MAX);
        let (reason, report) = deploy(&d, &dir, &runner).unwrap_err();
        assert!(reason.starts_with("not ready after"));
        assert!(report.get("logs").is_some());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn unsafe_or_incomplete_deployments_are_refused() {
        let bad_name =
            Json::parse(r#"{"id":"x","project_name":"a; rm -rf /","compose":{}}"#).unwrap();
        assert!(Deployment::parse(&bad_name).is_err());
        let no_token =
            Json::parse(r#"{"id":"x","compose":{},"logins":[{"registry":"r","username":"u"}]}"#)
                .unwrap();
        assert!(Deployment::parse(&no_token).is_err());
    }

    #[test]
    fn http_status_lines_are_read() {
        assert_eq!(http_status("HTTP/1.1 200 OK\r\n"), Some(200));
        assert_eq!(http_status("HTTP/1.1 503 Service Unavailable"), Some(503));
        assert_eq!(http_status(""), None);
    }
}
