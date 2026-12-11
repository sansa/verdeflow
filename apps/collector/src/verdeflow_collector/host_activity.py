"""What the measured host's CPUs did during a measurement window, recorded next
to the power samples so a result can be explained, not only reported:

- **CPU time per container** of the deployed stack (docker compose project
  `verdeflow`), from each container's cgroup v2 `cpu.stat` (user and system
  microseconds), so the application's, the database's and helpers' work can
  be told apart.
- **Context switches per container** (voluntary and involuntary), summed over
  the container's threads (`/proc/<tid>/status`). Threads that start or exit
  during the window are counted from when they are seen, so this is approximate.
- **Host CPU time** by mode (`/proc/stat`: user, system, idle, iowait, ...) and
  the host's total context switches and interrupts.
- **CPU idle states** (`/sys/devices/system/cpu/cpu*/cpuidle`): time and entry
  count per state, summed over CPUs, to show how deeply the cores rested.

A snapshot is taken just before and just after acquisition; the record holds
the differences. Anything the host does not provide (no Docker, no cpuidle,
cgroup v1) is left out rather than failing the measurement. Reading needs no
privileges.
"""
import glob
import os
import shutil
import subprocess
import time
from typing import Dict, List, Optional

PROJECT = os.environ.get("VERDEFLOW_COMPOSE_PROJECT", "verdeflow")
PROC_STAT_FIELDS = ["user", "nice", "system", "idle", "iowait", "irq", "softirq", "steal"]

# Tests point these at a fixture tree and replace the container lookups.
ROOT = ""
CONTAINER_LISTER = None
CONTAINER_PID = None
_CGROUP_CACHE: Dict[str, Optional[str]] = {}


def _read(path: str) -> Optional[str]:
    try:
        with open(ROOT + path) as f:
            return f.read()
    except OSError:
        return None


def list_containers() -> Dict[str, str]:
    """{service name: full container id} for the deployed compose project."""
    if CONTAINER_LISTER is not None:
        return CONTAINER_LISTER()
    if shutil.which("docker") is None:
        return {}
    try:
        out = subprocess.run(
            ["docker", "ps", "--no-trunc", "--filter", f"label=com.docker.compose.project={PROJECT}",
             "--format", '{{.ID}}\t{{.Label "com.docker.compose.service"}}'],
            capture_output=True, text=True, timeout=10, check=True).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    containers = {}
    for line in out.splitlines():
        cid, _, service = line.partition("\t")
        if cid:
            containers[service or cid[:12]] = cid
    return containers


def _container_pid(cid: str) -> Optional[int]:
    if CONTAINER_PID is not None:
        return CONTAINER_PID(cid)
    try:
        out = subprocess.run(["docker", "inspect", "--format", "{{.State.Pid}}", cid],
                             capture_output=True, text=True, timeout=10, check=True).stdout.strip()
        return int(out) if out.isdigit() and int(out) > 0 else None
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def _cgroup_dir(cid: str) -> Optional[str]:
    """The container's cgroup v2 directory: the usual systemd or cgroupfs path,
    or else the one its main process reports in /proc/<pid>/cgroup. None when
    the container's cgroup is not visible (e.g. Docker Desktop's VM)."""
    if cid in _CGROUP_CACHE:
        return _CGROUP_CACHE[cid]
    found = None
    for path in (f"/sys/fs/cgroup/system.slice/docker-{cid}.scope", f"/sys/fs/cgroup/docker/{cid}"):
        if os.path.isdir(ROOT + path):
            found = path
            break
    if found is None and (pid := _container_pid(cid)):
        for line in (_read(f"/proc/{pid}/cgroup") or "").splitlines():
            if line.startswith("0::"):
                path = "/sys/fs/cgroup" + line[3:].strip()
                if os.path.isdir(ROOT + path):
                    found = path
    _CGROUP_CACHE[cid] = found
    return found


def _container_snapshot(cid: str) -> Optional[dict]:
    cgroup = _cgroup_dir(cid)
    if cgroup is None:
        return None
    stat = _read(f"{cgroup}/cpu.stat") or ""
    cpu = {}
    for line in stat.splitlines():
        key, _, value = line.partition(" ")
        if key in ("usage_usec", "user_usec", "system_usec"):
            cpu[key] = int(value)
    voluntary = involuntary = threads = 0
    for tid in (_read(f"{cgroup}/cgroup.threads") or "").split():
        status = _read(f"/proc/{tid}/status")
        if status is None:
            continue
        threads += 1
        for line in status.splitlines():
            if line.startswith("voluntary_ctxt_switches:"):
                voluntary += int(line.split()[1])
            elif line.startswith("nonvoluntary_ctxt_switches:"):
                involuntary += int(line.split()[1])
    return {**cpu, "voluntary_ctxt_switches": voluntary, "nonvoluntary_ctxt_switches": involuntary, "threads": threads}


def _proc_stat() -> dict:
    snap = {}
    for line in (_read("/proc/stat") or "").splitlines():
        parts = line.split()
        if not parts:
            continue
        if parts[0] == "cpu":
            snap["cpu_ticks"] = {name: int(v) for name, v in zip(PROC_STAT_FIELDS, parts[1:])}
        elif parts[0] in ("ctxt", "intr"):
            snap[parts[0]] = int(parts[1])
    return snap


def _cpuidle() -> dict:
    """{state name: {"time_us", "usage"}} summed over CPUs."""
    states: Dict[str, dict] = {}
    for state_dir in sorted(glob.glob(ROOT + "/sys/devices/system/cpu/cpu[0-9]*/cpuidle/state[0-9]*")):
        path = state_dir[len(ROOT):]
        name = (_read(f"{path}/name") or os.path.basename(path)).strip()
        entry = states.setdefault(name, {"time_us": 0, "usage": 0})
        for key in ("time", "usage"):
            value = _read(f"{path}/{key}")
            if value is not None and value.strip().isdigit():
                entry["time_us" if key == "time" else "usage"] += int(value)
    return states


def snapshot(containers: Optional[Dict[str, str]] = None) -> dict:
    containers = list_containers() if containers is None else containers
    return {
        "monotonic_s": time.monotonic(),
        "clock_ticks_per_s": os.sysconf("SC_CLK_TCK") if hasattr(os, "sysconf") else 100,
        "cpus": os.cpu_count(),
        "proc_stat": _proc_stat(),
        "cpuidle": _cpuidle(),
        "containers": {service: snap for service, cid in containers.items()
                       if (snap := _container_snapshot(cid)) is not None},
    }


def _diff(a, b):
    """Recursive difference of matching numeric fields (b − a)."""
    if isinstance(a, dict) and isinstance(b, dict):
        return {k: d for k in b if k in a and (d := _diff(a[k], b[k])) is not None}
    if isinstance(a, (int, float)) and isinstance(b, (int, float)) and not isinstance(a, bool):
        return b - a
    return None


def record(start: dict, end: dict) -> dict:
    """The window's activity: differences between two snapshots, plus derived shares."""
    elapsed = end["monotonic_s"] - start["monotonic_s"]
    delta = {
        "elapsed_s": round(elapsed, 6),
        "cpus": end.get("cpus"),
        "containers": _diff(start.get("containers", {}), end.get("containers", {})),
        "host": _diff(start.get("proc_stat", {}), end.get("proc_stat", {})),
        "cpuidle": _diff(start.get("cpuidle", {}), end.get("cpuidle", {})),
    }
    ticks = delta["host"].get("cpu_ticks") or {}
    total = sum(ticks.values())
    if total > 0:
        delta["host"]["busy_share"] = round(1 - (ticks.get("idle", 0) + ticks.get("iowait", 0)) / total, 6)
    cpu_capacity_us = elapsed * (end.get("cpus") or 1) * 1_000_000
    if cpu_capacity_us > 0 and delta["cpuidle"]:
        delta["cpuidle_share"] = {name: round(v.get("time_us", 0) / cpu_capacity_us, 6) for name, v in delta["cpuidle"].items()}
    return delta
