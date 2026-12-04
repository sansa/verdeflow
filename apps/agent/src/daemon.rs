//! The always-on device agent (`vf-agent --daemon`), run by systemd on a lab
//! machine such as a Raspberry Pi. It authenticates with its host's revocable
//! device token, sends a heartbeat every few seconds so the control plane
//! knows the device is online, and starts the participant roles (target,
//! collector, load generator) the control plane assigns to it: each as a child
//! `vf-agent` process with that attempt's grant, exactly like the control
//! plane's local launcher does. It also sends the host's inventory on start,
//! about hourly, and when asked to refresh, but never while a role is running,
//! so collecting it does not disturb a measurement.

use std::process::{Child, Command};
use std::time::{Duration, Instant};

use crate::inventory::{self, LocalSystem};
use crate::json::Json;
use crate::transport::ControlPlaneClient;

#[derive(Clone)]
pub struct DaemonConfig {
    pub host: String,
    pub port: u16,
    pub token: String,
    /// The Python interpreter and repository checkout the collector role uses.
    pub python: String,
    pub repo_root: String,
}

const DEFAULT_INTERVAL: Duration = Duration::from_secs(10);
const INVENTORY_EVERY: Duration = Duration::from_secs(3600);
const REFUSED_RETRY: Duration = Duration::from_secs(60);

/// One assignment handed over by a heartbeat.
#[derive(Clone, Debug, PartialEq)]
pub struct Assignment {
    pub attempt: String,
    pub role: String,
    pub grant: String,
    pub ready_timeout_s: f64,
}

/// What a heartbeat reply asks of the agent.
#[derive(Clone, Debug, PartialEq)]
pub struct Reply {
    pub machine_identity: String,
    pub interval: Duration,
    pub refresh_inventory: bool,
    pub assignments: Vec<Assignment>,
    /// Deployments of the software under test to carry out (#65).
    pub deployments: Vec<crate::deploy::Deployment>,
}

pub fn parse_reply(body: &str) -> Result<Reply, String> {
    let doc = Json::parse(body)?;
    let machine_identity = doc
        .get("machine_identity")
        .and_then(Json::as_str)
        .ok_or("reply has no machine_identity")?
        .to_string();
    let interval = doc
        .get("heartbeat_interval_s")
        .and_then(Json::as_f64)
        .filter(|s| *s >= 1.0 && *s <= 300.0)
        .map_or(DEFAULT_INTERVAL, Duration::from_secs_f64);
    let refresh_inventory = doc
        .get("refresh_inventory")
        .and_then(Json::as_bool)
        .unwrap_or(false);
    let mut assignments = Vec::new();
    for item in doc
        .get("assignments")
        .and_then(Json::as_array)
        .unwrap_or(&[])
    {
        let field = |k: &str| item.get(k).and_then(Json::as_str).map(str::to_string);
        let (Some(attempt), Some(role), Some(grant)) =
            (field("attempt"), field("role"), field("grant"))
        else {
            return Err("an assignment is missing attempt, role, or grant".to_string());
        };
        if !matches!(role.as_str(), "target" | "collector" | "load_generator") {
            return Err(format!("unknown role {role}"));
        }
        let ready_timeout_s = item
            .get("ready_timeout_s")
            .and_then(Json::as_f64)
            .unwrap_or(120.0);
        assignments.push(Assignment {
            attempt,
            role,
            grant,
            ready_timeout_s,
        });
    }
    let mut deployments = Vec::new();
    for item in doc
        .get("deployments")
        .and_then(Json::as_array)
        .unwrap_or(&[])
    {
        match crate::deploy::Deployment::parse(item) {
            Ok(d) => deployments.push(d),
            Err(e) => log(&format!("ignoring a deployment: {e}")),
        }
    }
    Ok(Reply {
        machine_identity,
        interval,
        refresh_inventory,
        assignments,
        deployments,
    })
}

/// The child `vf-agent` arguments for a role (the grant goes in the
/// environment, never argv). Mirrors the control plane's AgentLauncher.
pub fn role_args(cfg: &DaemonConfig, machine: &str, a: &Assignment) -> Vec<String> {
    let mut args: Vec<String> = vec![
        "--host".into(),
        cfg.host.clone(),
        "--port".into(),
        cfg.port.to_string(),
        "--attempt".into(),
        a.attempt.clone(),
        "--machine".into(),
        machine.to_string(),
        "--ready-timeout".into(),
        format!("{}", a.ready_timeout_s.round() as u64),
        "--heartbeat-interval".into(),
        "5".into(),
    ];
    match a.role.as_str() {
        "collector" => args.extend([
            "--measure".into(),
            "--python".into(),
            cfg.python.clone(),
            "--repo-root".into(),
            cfg.repo_root.clone(),
        ]),
        "target" => args.extend(["--workload-seconds".into(), "0".into()]),
        "load_generator" => args.push("--load-generator".into()),
        _ => {}
    }
    args
}

struct Running {
    attempt: String,
    role: String,
    child: Child,
}

/// Runs until the process is stopped (systemd sends SIGTERM to the whole
/// control group, children included).
pub fn run(cfg: DaemonConfig) -> ! {
    let client = ControlPlaneClient::new(&cfg.host, cfg.port);
    let exe = std::env::current_exe()
        .map(|p| p.display().to_string())
        .unwrap_or_else(|_| "vf-agent".to_string());
    let mut running: Vec<Running> = Vec::new();
    let mut interval = DEFAULT_INTERVAL;
    let mut inventory_due = true;
    let mut last_inventory: Option<Instant> = None;
    let mut last_problem = String::new();
    log(&format!(
        "vf-agent {} daemon reporting to {}:{}",
        env!("CARGO_PKG_VERSION"),
        cfg.host,
        cfg.port
    ));

    loop {
        // Reap finished roles.
        running.retain_mut(|r| match r.child.try_wait() {
            Ok(Some(status)) => {
                log(&format!(
                    "{} for attempt {} exited: {status}",
                    r.role, r.attempt
                ));
                false
            }
            Ok(None) => true,
            Err(_) => false,
        });

        let hourly = last_inventory.map_or(true, |at| at.elapsed() >= INVENTORY_EVERY);
        let inventory = if (inventory_due || hourly) && running.is_empty() {
            Some(inventory::collect(&LocalSystem, &cfg.python))
        } else {
            None
        };
        let body = heartbeat_body(&running, inventory.as_ref());

        let mut wait = interval;
        match client.device_heartbeat(&cfg.token, &body) {
            Ok(response) if response.authorized() => match parse_reply(&response.body) {
                Ok(reply) => {
                    if !last_problem.is_empty() {
                        log(&format!("connected as {}", reply.machine_identity));
                        last_problem.clear();
                    }
                    if inventory.is_some() {
                        last_inventory = Some(Instant::now());
                    }
                    inventory_due = reply.refresh_inventory && inventory.is_none();
                    interval = reply.interval;
                    wait = interval;
                    for deployment in reply.deployments.clone() {
                        start_deployment(&cfg, deployment);
                    }
                    for assignment in &reply.assignments {
                        match spawn_role(&exe, &cfg, &reply.machine_identity, assignment) {
                            Ok(child) => {
                                log(&format!(
                                    "started {} for attempt {}",
                                    assignment.role, assignment.attempt
                                ));
                                running.push(Running {
                                    attempt: assignment.attempt.clone(),
                                    role: assignment.role.clone(),
                                    child,
                                });
                            }
                            Err(e) => log(&format!("could not start {}: {e}", assignment.role)),
                        }
                    }
                }
                Err(e) => problem(
                    &mut last_problem,
                    &format!("unreadable heartbeat reply: {e}"),
                ),
            },
            Ok(response) if response.status == 401 => {
                problem(
                    &mut last_problem,
                    "device token refused (revoked or wrong): create a new one on the Devices page",
                );
                wait = REFUSED_RETRY;
            }
            Ok(response) => problem(
                &mut last_problem,
                &format!("heartbeat refused: HTTP {}", response.status),
            ),
            Err(e) => problem(
                &mut last_problem,
                &format!(
                    "control plane unreachable at {}:{}: {e}",
                    cfg.host, cfg.port
                ),
            ),
        }
        std::thread::sleep(wait);
    }
}

/// Carries out a deployment on its own thread, so heartbeats go on meanwhile.
fn start_deployment(cfg: &DaemonConfig, deployment: crate::deploy::Deployment) {
    let cfg = cfg.clone();
    log(&format!("deploying {}", deployment.id));
    std::thread::spawn(move || {
        let client = ControlPlaneClient::new(&cfg.host, cfg.port);
        let send = |state: &str, report: Json, error: Option<String>| {
            let mut pairs = vec![("state", Json::Str(state.to_string())), ("report", report)];
            if let Some(e) = error {
                pairs.push(("error", Json::Str(e)));
            }
            if let Err(e) = client.device_deployment_report(
                &cfg.token,
                &deployment.id,
                &Json::obj(pairs).dump(),
            ) {
                log(&format!(
                    "could not report deployment {}: {e}",
                    deployment.id
                ));
            }
        };
        send("deploying", Json::obj(vec![]), None);
        match crate::deploy::deploy(
            &deployment,
            &crate::deploy::state_dir(),
            &crate::deploy::SystemRunner,
        ) {
            Ok(report) => {
                log(&format!("deployment {} is ready", deployment.id));
                send("ready", report, None);
            }
            Err((reason, report)) => {
                log(&format!("deployment {} failed: {reason}", deployment.id));
                send("failed", report, Some(reason));
            }
        }
    });
}

fn heartbeat_body(running: &[Running], inventory: Option<&Json>) -> String {
    let roles = running
        .iter()
        .map(|r| {
            Json::obj(vec![
                ("attempt", Json::Str(r.attempt.clone())),
                ("role", Json::Str(r.role.clone())),
            ])
        })
        .collect();
    let mut pairs = vec![(
        "info",
        Json::obj(vec![
            ("version", Json::Str(env!("CARGO_PKG_VERSION").to_string())),
            ("arch", Json::Str(std::env::consts::ARCH.to_string())),
            ("os", Json::Str(std::env::consts::OS.to_string())),
            (
                "hostname",
                Json::opt_str(
                    std::fs::read_to_string("/proc/sys/kernel/hostname")
                        .ok()
                        .map(|h| h.trim().to_string()),
                ),
            ),
            ("running", Json::Arr(roles)),
        ]),
    )];
    if let Some(inventory) = inventory {
        pairs.push(("inventory", inventory.clone()));
    }
    Json::obj(pairs).dump()
}

fn spawn_role(
    exe: &str,
    cfg: &DaemonConfig,
    machine: &str,
    a: &Assignment,
) -> std::io::Result<Child> {
    Command::new(exe)
        .args(role_args(cfg, machine, a))
        .env("VF_AGENT_GRANT", &a.grant)
        .env("VERDEFLOW_PYTHON", &cfg.python)
        .env("VERDEFLOW_REPO_ROOT", &cfg.repo_root)
        .spawn()
}

/// Logs a problem once until it changes or the connection recovers.
fn problem(last: &mut String, message: &str) {
    if last != message {
        log(message);
        *last = message.to_string();
    }
}

fn log(message: &str) {
    println!("[vf-agent] {message}");
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cfg() -> DaemonConfig {
        DaemonConfig {
            host: "10.0.0.2".into(),
            port: 3000,
            token: "vfdev_x".into(),
            python: "/opt/venv/bin/python".into(),
            repo_root: "/opt/verdeflow".into(),
        }
    }

    #[test]
    fn a_reply_with_assignments_is_parsed() {
        let reply = parse_reply(
            r#"{"machine_identity":"reg:host/pi-01","heartbeat_interval_s":10,"refresh_inventory":true,
                "assignments":[{"attempt":"a-1","role":"collector","grant":"vfgrant_s","ready_timeout_s":150.0}]}"#,
        )
        .unwrap();
        assert_eq!(reply.machine_identity, "reg:host/pi-01");
        assert_eq!(reply.interval, Duration::from_secs(10));
        assert!(reply.refresh_inventory);
        assert_eq!(reply.assignments.len(), 1);
        assert_eq!(reply.assignments[0].role, "collector");
        assert_eq!(reply.assignments[0].ready_timeout_s, 150.0);
    }

    #[test]
    fn an_unknown_role_or_missing_grant_is_refused() {
        assert!(parse_reply(
            r#"{"machine_identity":"m","assignments":[{"attempt":"a","role":"root","grant":"g"}]}"#
        )
        .is_err());
        assert!(parse_reply(
            r#"{"machine_identity":"m","assignments":[{"attempt":"a","role":"target"}]}"#
        )
        .is_err());
    }

    #[test]
    fn an_out_of_range_interval_falls_back_to_the_default() {
        let reply =
            parse_reply(r#"{"machine_identity":"m","heartbeat_interval_s":0,"assignments":[]}"#)
                .unwrap();
        assert_eq!(reply.interval, DEFAULT_INTERVAL);
    }

    #[test]
    fn role_arguments_match_the_local_launcher() {
        let a = Assignment {
            attempt: "a-1".into(),
            role: "collector".into(),
            grant: "vfgrant_secret".into(),
            ready_timeout_s: 149.6,
        };
        let args = role_args(&cfg(), "reg:host/pi-01", &a);
        let joined = args.join(" ");
        assert!(joined.starts_with("--host 10.0.0.2 --port 3000 --attempt a-1 --machine reg:host/pi-01 --ready-timeout 150"));
        assert!(
            joined.ends_with("--measure --python /opt/venv/bin/python --repo-root /opt/verdeflow")
        );
        assert!(
            !joined.contains("vfgrant_secret"),
            "the grant never goes in argv"
        );

        let target = Assignment {
            role: "target".into(),
            ..a.clone()
        };
        assert!(role_args(&cfg(), "m", &target)
            .join(" ")
            .ends_with("--workload-seconds 0"));
        let load = Assignment {
            role: "load_generator".into(),
            ..a
        };
        assert!(role_args(&cfg(), "m", &load)
            .join(" ")
            .ends_with("--load-generator"));
    }

    #[test]
    fn the_heartbeat_body_carries_info_and_an_optional_inventory() {
        let body = heartbeat_body(
            &[],
            Some(&Json::obj(vec![("hostname", Json::Str("pi".into()))])),
        );
        let doc = Json::parse(&body).unwrap();
        assert_eq!(
            doc.get("info").unwrap().get("version").unwrap().as_str(),
            Some(env!("CARGO_PKG_VERSION"))
        );
        assert_eq!(
            doc.get("inventory")
                .unwrap()
                .get("hostname")
                .unwrap()
                .as_str(),
            Some("pi")
        );
        assert!(Json::parse(&heartbeat_body(&[], None))
            .unwrap()
            .get("inventory")
            .is_none());
    }
}
