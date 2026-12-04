//! The host's inventory for research provenance: OS, kernel, architecture,
//! board, CPU, memory, firmware, runtimes, and the measurement sources this
//! host can use (Raspberry Pi 5 PMIC, PowerJoular, CodeCarbon, Intel RAPL,
//! CPU utilization). The device agent sends it when it starts, about hourly,
//! and when the control plane asks for a refresh. Everything is read from local
//! files and commands; anything unknown is null, never guessed.

use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::clock::now_utc;
use crate::json::Json;

/// What the inventory reads from the host; tests substitute a fixture.
pub trait System {
    /// A file's contents, or None if it cannot be read.
    fn read(&self, path: &str) -> Option<String>;
    /// A command's stdout (stderr when stdout is empty) if it exits 0 in time.
    fn run(&self, program: &str, args: &[&str]) -> Option<String>;
    /// A command's combined stdout and stderr whatever its exit status, or
    /// None if it could not be started (or timed out).
    fn output(&self, program: &str, args: &[&str]) -> Option<String>;
    /// The full path of a program on PATH.
    fn which(&self, program: &str) -> Option<String>;
    fn exists(&self, path: &str) -> bool;
}

/// The real host.
pub struct LocalSystem;

const COMMAND_TIMEOUT: Duration = Duration::from_secs(15);

impl System for LocalSystem {
    fn read(&self, path: &str) -> Option<String> {
        std::fs::read_to_string(path).ok()
    }

    fn run(&self, program: &str, args: &[&str]) -> Option<String> {
        let (ok, stdout, stderr) = run_command(program, args)?;
        if !ok {
            return None;
        }
        Some(if stdout.is_empty() { stderr } else { stdout })
    }

    fn output(&self, program: &str, args: &[&str]) -> Option<String> {
        let (_, stdout, stderr) = run_command(program, args)?;
        Some(format!("{stdout}\n{stderr}").trim().to_string())
    }

    fn which(&self, program: &str) -> Option<String> {
        let path = std::env::var("PATH").unwrap_or_default();
        let found = path
            .split(':')
            .chain(["/usr/sbin", "/usr/local/bin", "/usr/bin"])
            .map(|dir| Path::new(dir).join(program))
            .find(|candidate| candidate.is_file())
            .map(|p| p.display().to_string());
        found
    }

    fn exists(&self, path: &str) -> bool {
        Path::new(path).exists()
    }
}

/// Runs a command with a timeout: (exited 0, stdout, stderr), or None if it
/// could not be started or ran too long.
fn run_command(program: &str, args: &[&str]) -> Option<(bool, String, String)> {
    let mut child = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .ok()?;
    let started = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if started.elapsed() > COMMAND_TIMEOUT => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(20)),
            Err(_) => return None,
        }
    }
    let output = child.wait_with_output().ok()?;
    Some((
        output.status.success(),
        String::from_utf8_lossy(&output.stdout).trim().to_string(),
        String::from_utf8_lossy(&output.stderr).trim().to_string(),
    ))
}

/// The inventory document. `python` is the interpreter the collector runs with.
pub fn collect(sys: &dyn System, python: &str) -> Json {
    let os_release = sys.read("/etc/os-release").unwrap_or_default();
    let meminfo = sys.read("/proc/meminfo").unwrap_or_default();
    let lscpu = sys.run("lscpu", &[]).unwrap_or_default();
    let cpuinfo = sys.read("/proc/cpuinfo").unwrap_or_default();
    let cpufreq = "/sys/devices/system/cpu/cpu0/cpufreq";

    Json::obj(vec![
        ("collected_at", Json::Str(now_utc())),
        (
            "agent_version",
            Json::Str(env!("CARGO_PKG_VERSION").to_string()),
        ),
        (
            "hostname",
            Json::opt_str(trimmed(sys.read("/proc/sys/kernel/hostname"))),
        ),
        ("arch", Json::Str(std::env::consts::ARCH.to_string())),
        (
            "os",
            Json::obj(vec![
                (
                    "pretty_name",
                    Json::opt_str(key_value(&os_release, "PRETTY_NAME")),
                ),
                ("id", Json::opt_str(key_value(&os_release, "ID"))),
                (
                    "version_id",
                    Json::opt_str(key_value(&os_release, "VERSION_ID")),
                ),
                (
                    "kernel",
                    Json::opt_str(trimmed(sys.read("/proc/sys/kernel/osrelease"))),
                ),
            ]),
        ),
        ("board", board(sys)),
        (
            "cpu",
            Json::obj(vec![
                (
                    "model",
                    Json::opt_str(
                        colon_value(&lscpu, "Model name")
                            .or_else(|| colon_value(&cpuinfo, "model name")),
                    ),
                ),
                ("vendor", Json::opt_str(colon_value(&lscpu, "Vendor ID"))),
                ("logical_cores", num_opt(logical_cores(&cpuinfo))),
                (
                    "max_mhz",
                    num_opt(khz_to_mhz(sys.read(&format!("{cpufreq}/cpuinfo_max_freq")))),
                ),
                (
                    "min_mhz",
                    num_opt(khz_to_mhz(sys.read(&format!("{cpufreq}/cpuinfo_min_freq")))),
                ),
                (
                    "governor",
                    Json::opt_str(trimmed(sys.read(&format!("{cpufreq}/scaling_governor")))),
                ),
                // The frequency range the governor may use now: a cap set for
                // the experiment shows here (scaling_max below max_mhz).
                (
                    "scaling_max_mhz",
                    num_opt(khz_to_mhz(sys.read(&format!("{cpufreq}/scaling_max_freq")))),
                ),
                (
                    "scaling_min_mhz",
                    num_opt(khz_to_mhz(sys.read(&format!("{cpufreq}/scaling_min_freq")))),
                ),
                // Raspberry Pi: the firmware's configured ARM frequency (config.txt arm_freq).
                (
                    "arm_freq_mhz",
                    num_opt(
                        sys.run("vcgencmd", &["get_config", "arm_freq"])
                            .and_then(|v| v.split('=').nth(1).and_then(|n| n.trim().parse().ok())),
                    ),
                ),
            ]),
        ),
        ("storage", storage(sys)),
        (
            "memory",
            Json::obj(vec![
                ("total_bytes", num_opt(meminfo_bytes(&meminfo, "MemTotal"))),
                (
                    "swap_total_bytes",
                    num_opt(meminfo_bytes(&meminfo, "SwapTotal")),
                ),
            ]),
        ),
        ("firmware", firmware(sys)),
        (
            "runtimes",
            Json::obj(vec![
                (
                    "python",
                    Json::opt_str(sys.run(python, &["--version"]).map(first_line)),
                ),
                (
                    "java",
                    Json::opt_str(sys.run("java", &["-version"]).map(first_line)),
                ),
                (
                    "docker",
                    Json::opt_str(sys.run("docker", &["--version"]).map(first_line)),
                ),
            ]),
        ),
        ("sources", Json::Arr(detect_sources(sys, python))),
    ])
}

/// Each measurement source the collector supports: {kind, available, detail}.
pub fn detect_sources(sys: &dyn System, python: &str) -> Vec<Json> {
    let source = |kind: &str, available: bool, detail: String| {
        Json::obj(vec![
            ("kind", Json::Str(kind.to_string())),
            ("available", Json::Bool(available)),
            ("detail", Json::Str(detail)),
        ])
    };
    let mut sources = Vec::new();

    let pmic = sys.run("vcgencmd", &["pmic_read_adc"]);
    let pmic_ok = pmic.as_deref().is_some_and(|out| out.contains("current("));
    sources.push(source(
        "pi5_pmic",
        pmic_ok,
        match (&pmic, sys.which("vcgencmd")) {
            _ if pmic_ok => "vcgencmd pmic_read_adc reports rail currents and voltages".to_string(),
            (_, Some(_)) => {
                "vcgencmd is present but pmic_read_adc gave no rail readings (Pi 5 only)"
                    .to_string()
            }
            (_, None) => "vcgencmd not found".to_string(),
        },
    ));

    // Installed is not enough: a build for a newer glibc than the host's is on
    // PATH but cannot start. `powerjoular -h` shows whether it loads at all.
    let powerjoular = sys.which("powerjoular");
    let broken = powerjoular
        .as_ref()
        .and_then(|path| sys.output(path, &["-h"]))
        .and_then(|out| loader_error(&out));
    let service = sys
        .run("systemctl", &["is-active", "powerjoular"])
        .is_some_and(|s| s.trim() == "active");
    sources.push(source(
        "powerjoular",
        powerjoular.is_some() && broken.is_none(),
        match (&powerjoular, &broken) {
            (Some(path), Some(error)) => format!("{path} is installed but cannot run: {error}"),
            (Some(path), None) if service => format!("{path} (powerjoular.service active)"),
            (Some(path), None) => path.clone(),
            (None, _) => "powerjoular not found on PATH".to_string(),
        },
    ));

    let codecarbon = sys.run(
        python,
        &["-c", "import codecarbon; print(codecarbon.__version__)"],
    );
    sources.push(source(
        "codecarbon",
        codecarbon.is_some(),
        codecarbon.map_or_else(
            || format!("python module codecarbon not importable with {python}"),
            |v| format!("codecarbon {}", first_line(v)),
        ),
    ));

    let rapl = "/sys/class/powercap/intel-rapl:0/energy_uj";
    let rapl_readable = sys.read(rapl).is_some();
    sources.push(source(
        "rapl",
        rapl_readable,
        if rapl_readable {
            format!("{rapl} readable")
        } else if sys.exists(rapl) {
            format!("{rapl} exists but is not readable by this user")
        } else {
            "no Intel RAPL powercap zone".to_string()
        },
    ));

    let psutil = sys.run(python, &["-c", "import psutil; print(psutil.__version__)"]);
    sources.push(source(
        "utilization_tdp",
        psutil.is_some(),
        psutil.map_or_else(
            || format!("python module psutil not importable with {python}"),
            |v| format!("psutil {}", first_line(v)),
        ),
    ));

    sources
}

/// The first line of a program's output that says it could not be loaded
/// (a missing shared library or glibc version, or a binary for another CPU).
pub fn loader_error(output: &str) -> Option<String> {
    const MARKERS: [&str; 5] = [
        "GLIBC_",
        "error while loading shared libraries",
        "not found (required by",
        "Exec format error",
        "cannot execute binary file",
    ];
    output
        .lines()
        .find(|line| MARKERS.iter().any(|m| line.contains(m)))
        .map(|line| line.trim().to_string())
}

/// The device the root filesystem is on: NVMe, SD card or eMMC, or USB/SATA,
/// with its model and size. An SD card's latency would dominate database timing.
fn storage(sys: &dyn System) -> Json {
    let mounts = sys.read("/proc/mounts").unwrap_or_default();
    let root = mounts
        .lines()
        .filter_map(|l| {
            let mut f = l.split_whitespace();
            let (device, mount, fs) = (f.next()?, f.next()?, f.next()?);
            (mount == "/").then(|| (device.to_string(), fs.to_string()))
        })
        .next_back();
    let Some((device, fs)) = root else {
        return Json::Null;
    };
    let name = device.trim_start_matches("/dev/");
    let disk = root_disk(name);
    let (kind, model_file) = match disk.as_deref() {
        Some(d) if d.starts_with("nvme") => ("nvme", "device/model"),
        Some(d) if d.starts_with("mmcblk") => ("sd_or_emmc", "device/name"),
        Some(d) if d.starts_with("sd") => ("usb_or_sata", "device/model"),
        _ => ("other", ""),
    };
    let block = disk.as_ref().map(|d| format!("/sys/block/{d}"));
    let model = block
        .as_ref()
        .filter(|_| !model_file.is_empty())
        .and_then(|b| trimmed(sys.read(&format!("{b}/{model_file}"))));
    let size = block
        .as_ref()
        .and_then(|b| trimmed(sys.read(&format!("{b}/size"))))
        .and_then(|s| s.parse::<f64>().ok())
        .map(|sectors| sectors * 512.0);
    Json::obj(vec![
        ("root_device", Json::Str(device)),
        ("filesystem", Json::Str(fs)),
        ("kind", Json::Str(kind.to_string())),
        ("model", Json::opt_str(model)),
        ("size_bytes", num_opt(size)),
    ])
}

/// The whole disk for a partition name: nvme0n1p2 -> nvme0n1, mmcblk0p2 ->
/// mmcblk0, sda2 -> sda.
pub fn root_disk(partition: &str) -> Option<String> {
    if partition.starts_with("nvme") || partition.starts_with("mmcblk") {
        let cut = partition.rfind('p').filter(|&i| {
            partition[i + 1..].chars().all(|c| c.is_ascii_digit()) && i + 1 < partition.len()
        });
        return Some(cut.map_or(partition, |i| &partition[..i]).to_string());
    }
    if partition.starts_with("sd") {
        return Some(
            partition
                .trim_end_matches(|c: char| c.is_ascii_digit())
                .to_string(),
        );
    }
    None
}

fn board(sys: &dyn System) -> Json {
    // Raspberry Pi and other device-tree boards; DMI on PCs.
    let model = trimmed(
        sys.read("/proc/device-tree/model")
            .map(|m| m.replace('\0', "")),
    )
    .or_else(|| {
        let vendor = trimmed(sys.read("/sys/class/dmi/id/sys_vendor"));
        let product = trimmed(sys.read("/sys/class/dmi/id/product_name"));
        match (vendor, product) {
            (Some(v), Some(p)) => Some(format!("{v} {p}")),
            (v, p) => v.or(p),
        }
    });
    let revision = colon_value(&sys.read("/proc/cpuinfo").unwrap_or_default(), "Revision");
    Json::obj(vec![
        ("model", Json::opt_str(model)),
        ("revision", Json::opt_str(revision)),
    ])
}

fn firmware(sys: &dyn System) -> Json {
    // Raspberry Pi firmware and throttling state (vcgencmd); null elsewhere.
    Json::obj(vec![
        (
            "version",
            Json::opt_str(
                sys.run("vcgencmd", &["version"])
                    .map(|v| v.lines().take(3).collect::<Vec<_>>().join(" | ")),
            ),
        ),
        (
            "throttled",
            Json::opt_str(sys.run("vcgencmd", &["get_throttled"]).map(first_line)),
        ),
    ])
}

fn logical_cores(cpuinfo: &str) -> Option<f64> {
    let counted = cpuinfo
        .lines()
        .filter(|l| l.starts_with("processor"))
        .count();
    if counted > 0 {
        return Some(counted as f64);
    }
    std::thread::available_parallelism()
        .ok()
        .map(|n| n.get() as f64)
}

fn num_opt(value: Option<f64>) -> Json {
    value.map_or(Json::Null, Json::Num)
}

fn trimmed(value: Option<String>) -> Option<String> {
    value
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

fn first_line(text: String) -> String {
    text.lines().next().unwrap_or("").trim().to_string()
}

fn khz_to_mhz(value: Option<String>) -> Option<f64> {
    trimmed(value)?.parse::<f64>().ok().map(|khz| khz / 1000.0)
}

/// `KEY=value` or `KEY="value"` (os-release).
pub fn key_value(text: &str, key: &str) -> Option<String> {
    text.lines()
        .find_map(|l| l.strip_prefix(&format!("{key}=")))
        .map(|v| v.trim().trim_matches('"').to_string())
        .filter(|v| !v.is_empty())
}

/// `Key : value` or `Key: value` (lscpu, /proc/cpuinfo).
pub fn colon_value(text: &str, key: &str) -> Option<String> {
    text.lines()
        .find_map(|line| {
            let (k, v) = line.split_once(':')?;
            (k.trim() == key).then(|| v.trim().to_string())
        })
        .filter(|v| !v.is_empty())
}

/// A /proc/meminfo field (kB) in bytes.
pub fn meminfo_bytes(text: &str, key: &str) -> Option<f64> {
    let value = colon_value(text, key)?;
    let kb: f64 = value.split_whitespace().next()?.parse().ok()?;
    Some(kb * 1024.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    struct Fixture {
        files: HashMap<&'static str, &'static str>,
        commands: HashMap<String, &'static str>,
        outputs: HashMap<String, &'static str>,
        programs: Vec<&'static str>,
    }

    impl System for Fixture {
        fn read(&self, path: &str) -> Option<String> {
            self.files.get(path).map(|s| s.to_string())
        }
        fn run(&self, program: &str, args: &[&str]) -> Option<String> {
            let key = std::iter::once(program)
                .chain(args.iter().copied())
                .collect::<Vec<_>>()
                .join(" ");
            self.commands.get(&key).map(|s| s.to_string())
        }
        fn output(&self, program: &str, args: &[&str]) -> Option<String> {
            let key = std::iter::once(program)
                .chain(args.iter().copied())
                .collect::<Vec<_>>()
                .join(" ");
            self.outputs.get(&key).map(|s| s.to_string())
        }
        fn which(&self, program: &str) -> Option<String> {
            self.programs
                .contains(&program)
                .then(|| format!("/usr/bin/{program}"))
        }
        fn exists(&self, path: &str) -> bool {
            self.files.contains_key(path)
        }
    }

    fn pi5() -> Fixture {
        Fixture {
            files: HashMap::from([
                ("/etc/os-release", "PRETTY_NAME=\"Debian GNU/Linux 12 (bookworm)\"\nID=debian\nVERSION_ID=\"12\"\n"),
                ("/proc/sys/kernel/osrelease", "6.6.51+rpt-rpi-2712\n"),
                ("/proc/sys/kernel/hostname", "dataslingpi\n"),
                ("/proc/device-tree/model", "Raspberry Pi 5 Model B Rev 1.0\0"),
                ("/proc/meminfo", "MemTotal:        8245632 kB\nSwapTotal:        204796 kB\n"),
                ("/proc/cpuinfo", "processor\t: 0\nprocessor\t: 1\nprocessor\t: 2\nprocessor\t: 3\nRevision\t: d04170\n"),
                ("/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq", "2400000\n"),
                ("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor", "ondemand\n"),
                ("/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq", "2000000\n"),
                ("/proc/mounts", "/dev/nvme0n1p2 / ext4 rw,noatime 0 0\n/dev/nvme0n1p1 /boot/firmware vfat rw 0 0\n"),
                ("/sys/block/nvme0n1/device/model", "Samsung SSD 980 500GB\n"),
                ("/sys/block/nvme0n1/size", "976773168\n"),
            ]),
            commands: HashMap::from([
                ("lscpu".to_string(), "Architecture: aarch64\nVendor ID: ARM\nModel name: Cortex-A76\n"),
                ("vcgencmd pmic_read_adc".to_string(), "VDD_CORE_A current(7)=0.73A\nVDD_CORE_V volt(15)=0.72V"),
                ("vcgencmd get_throttled".to_string(), "throttled=0x0"),
                ("systemctl is-active powerjoular".to_string(), "active"),
                ("python3 --version".to_string(), "Python 3.11.2"),
            ]),
            outputs: HashMap::from([(
                "/usr/bin/powerjoular -h".to_string(),
                "PowerJoular usage: powerjoular [options]",
            )]),
            programs: vec!["vcgencmd", "powerjoular"],
        }
    }

    #[test]
    fn a_pi5_inventory_reports_os_board_cpu_memory_and_sources() {
        let inv = collect(&pi5(), "python3");
        let get = |path: &[&str]| path.iter().try_fold(&inv, |v, k| v.get(k)).cloned();
        assert_eq!(
            get(&["os", "pretty_name"]).unwrap().as_str(),
            Some("Debian GNU/Linux 12 (bookworm)")
        );
        assert_eq!(
            get(&["os", "kernel"]).unwrap().as_str(),
            Some("6.6.51+rpt-rpi-2712")
        );
        assert_eq!(
            get(&["board", "model"]).unwrap().as_str(),
            Some("Raspberry Pi 5 Model B Rev 1.0")
        );
        assert_eq!(
            get(&["board", "revision"]).unwrap().as_str(),
            Some("d04170")
        );
        assert_eq!(get(&["cpu", "model"]).unwrap().as_str(), Some("Cortex-A76"));
        assert_eq!(get(&["cpu", "logical_cores"]).unwrap().as_f64(), Some(4.0));
        assert_eq!(get(&["cpu", "max_mhz"]).unwrap().as_f64(), Some(2400.0));
        assert_eq!(
            get(&["cpu", "governor"]).unwrap().as_str(),
            Some("ondemand")
        );
        assert_eq!(
            get(&["memory", "total_bytes"]).unwrap().as_f64(),
            Some(8_245_632.0 * 1024.0)
        );
        assert_eq!(
            get(&["runtimes", "python"]).unwrap().as_str(),
            Some("Python 3.11.2")
        );
        assert!(get(&["runtimes", "java"]).unwrap().is_null());

        let sources = get(&["sources"]).unwrap();
        let available: Vec<(String, bool)> = sources
            .as_array()
            .unwrap()
            .iter()
            .map(|s| {
                (
                    s.get("kind").unwrap().as_str().unwrap().to_string(),
                    s.get("available").unwrap().as_bool().unwrap(),
                )
            })
            .collect();
        assert_eq!(
            available,
            vec![
                ("pi5_pmic".to_string(), true),
                ("powerjoular".to_string(), true),
                ("codecarbon".to_string(), false),
                ("rapl".to_string(), false),
                ("utilization_tdp".to_string(), false),
            ]
        );
        // The document round-trips as JSON.
        assert_eq!(Json::parse(&inv.dump()).unwrap(), inv);
    }

    #[test]
    fn an_installed_codecarbon_is_detected_with_its_version() {
        let mut sys = pi5();
        sys.commands.insert(
            "python3 -c import codecarbon; print(codecarbon.__version__)".to_string(),
            "2.8.3",
        );
        let sources = detect_sources(&sys, "python3");
        let codecarbon = sources
            .iter()
            .find(|s| s.get("kind").unwrap().as_str() == Some("codecarbon"))
            .unwrap();
        assert_eq!(codecarbon.get("available").unwrap().as_bool(), Some(true));
        assert_eq!(
            codecarbon.get("detail").unwrap().as_str(),
            Some("codecarbon 2.8.3")
        );
    }

    #[test]
    fn a_powerjoular_that_cannot_load_is_not_available() {
        let mut sys = pi5();
        sys.outputs.insert(
            "/usr/bin/powerjoular -h".to_string(),
            "powerjoular: /lib/aarch64-linux-gnu/libc.so.6: version `GLIBC_2.38' not found (required by powerjoular)",
        );
        let sources = detect_sources(&sys, "python3");
        let pj = sources
            .iter()
            .find(|s| s.get("kind").unwrap().as_str() == Some("powerjoular"))
            .unwrap();
        assert_eq!(pj.get("available").unwrap().as_bool(), Some(false));
        assert!(pj.get("detail").unwrap().as_str().unwrap().contains(
            "cannot run: powerjoular: /lib/aarch64-linux-gnu/libc.so.6: version `GLIBC_2.38'"
        ));
    }

    #[test]
    fn storage_and_the_frequency_cap_are_reported() {
        let inv = collect(&pi5(), "python3");
        let storage = inv.get("storage").unwrap();
        assert_eq!(storage.get("kind").unwrap().as_str(), Some("nvme"));
        assert_eq!(
            storage.get("model").unwrap().as_str(),
            Some("Samsung SSD 980 500GB")
        );
        assert_eq!(
            storage.get("size_bytes").unwrap().as_f64(),
            Some(976_773_168.0 * 512.0)
        );
        assert_eq!(
            inv.get("cpu")
                .unwrap()
                .get("scaling_max_mhz")
                .unwrap()
                .as_f64(),
            Some(2000.0)
        );
    }

    #[test]
    fn partitions_map_to_their_disk() {
        assert_eq!(root_disk("nvme0n1p2").as_deref(), Some("nvme0n1"));
        assert_eq!(root_disk("mmcblk0p2").as_deref(), Some("mmcblk0"));
        assert_eq!(root_disk("sda2").as_deref(), Some("sda"));
        assert_eq!(root_disk("root"), None);
    }
}
