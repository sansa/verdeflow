import io
import json

from verdeflow_collector import host_activity, measure

CID = "a" * 64


def write(root, path, text):
    full = root / path.lstrip("/")
    full.parent.mkdir(parents=True, exist_ok=True)
    full.write_text(text)


def host(root, *, usage, user, system, ctxt, idle_ticks, user_ticks, wfi_time, wfi_usage, vol, invol):
    """A fake host: one container (two threads), /proc/stat, and one idle state on two CPUs."""
    cg = f"/sys/fs/cgroup/system.slice/docker-{CID}.scope"
    write(root, f"{cg}/cpu.stat", f"usage_usec {usage}\nuser_usec {user}\nsystem_usec {system}\nnr_periods 0\n")
    write(root, f"{cg}/cgroup.threads", "101\n102\n")
    for tid in (101, 102):
        write(root, f"/proc/{tid}/status", f"Name:\tjava\nvoluntary_ctxt_switches:\t{vol}\nnonvoluntary_ctxt_switches:\t{invol}\n")
    write(root, "/proc/stat", f"cpu  {user_ticks} 0 50 {idle_ticks} 10 0 0 0 0 0\ncpu0 1 2 3 4\nintr 9000 1 2\nctxt {ctxt}\n")
    for cpu in (0, 1):
        base = f"/sys/devices/system/cpu/cpu{cpu}/cpuidle/state0"
        write(root, f"{base}/name", "WFI\n")
        write(root, f"{base}/time", f"{wfi_time}\n")
        write(root, f"{base}/usage", f"{wfi_usage}\n")


def test_records_container_cpu_context_switches_host_share_and_idle_states(tmp_path, monkeypatch):
    monkeypatch.setattr(host_activity, "ROOT", str(tmp_path))
    monkeypatch.setattr(host_activity, "_CGROUP_CACHE", {})
    monkeypatch.setattr(host_activity, "CONTAINER_PID", lambda cid: None)
    containers = {"app": CID, "gone": "b" * 64}  # a container without a cgroup is skipped
    host(tmp_path, usage=1_000, user=800, system=200, ctxt=500, idle_ticks=1_000, user_ticks=100,
         wfi_time=0, wfi_usage=0, vol=10, invol=1)
    start = host_activity.snapshot(containers)
    host(tmp_path, usage=301_000, user=240_800, system=60_200, ctxt=2_500, idle_ticks=1_300, user_ticks=200,
         wfi_time=500_000, wfi_usage=40, vol=60, invol=3)
    end = host_activity.snapshot(containers)
    end["monotonic_s"] = start["monotonic_s"] + 2.0
    end["cpus"] = 2

    rec = host_activity.record(start, end)
    assert rec["elapsed_s"] == 2.0
    assert list(rec["containers"]) == ["app"]
    app = rec["containers"]["app"]
    assert (app["usage_usec"], app["user_usec"], app["system_usec"]) == (300_000, 240_000, 60_000)
    assert (app["voluntary_ctxt_switches"], app["nonvoluntary_ctxt_switches"]) == (100, 4)  # two threads
    assert rec["host"]["ctxt"] == 2_000
    assert rec["host"]["cpu_ticks"]["idle"] == 300
    assert rec["host"]["busy_share"] == 0.25  # 100 user ticks of 400
    assert rec["cpuidle"]["WFI"] == {"time_us": 1_000_000, "usage": 80}  # summed over both CPUs
    assert rec["cpuidle_share"]["WFI"] == 0.25  # 1 s of 2 CPUs × 2 s


def test_a_host_without_docker_cgroups_or_cpuidle_still_records_what_it_has(tmp_path, monkeypatch):
    monkeypatch.setattr(host_activity, "ROOT", str(tmp_path))
    monkeypatch.setattr(host_activity, "CONTAINER_LISTER", lambda: {})
    write(tmp_path, "/proc/stat", "cpu  1 0 0 9 0 0 0 0\nctxt 10\n")
    start = host_activity.snapshot()
    write(tmp_path, "/proc/stat", "cpu  2 0 0 11 0 0 0 0\nctxt 15\n")
    rec = host_activity.record(start, host_activity.snapshot())
    assert rec["containers"] == {} and rec["cpuidle"] == {}
    assert rec["host"]["ctxt"] == 5
    assert "cpuidle_share" not in rec


def test_on_a_pi_the_native_evidence_carries_host_activity(monkeypatch, capsys, tmp_path):
    monkeypatch.setattr(host_activity, "ROOT", str(tmp_path))
    monkeypatch.setattr(host_activity, "_CGROUP_CACHE", {})
    monkeypatch.setattr(host_activity, "CONTAINER_LISTER", lambda: {"app": CID})
    host(tmp_path, usage=0, user=0, system=0, ctxt=0, idle_ticks=0, user_ticks=0, wfi_time=0, wfi_usage=0, vol=0, invol=0)
    # A Raspberry Pi: the throttling check wraps the native readings, and activity joins them.
    monkeypatch.setattr(measure.host_checks, "VCGENCMD_PRESENT", lambda: True)
    monkeypatch.setattr(measure.host_checks, "THROTTLED_READER", lambda: 0)
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps({"source": "simulated", "window_s": 0.2, "sample_rate_hz": 10})))
    assert measure.main() == 0
    doc = json.loads(capsys.readouterr().out)
    activity = doc["raw"]["host_activity"]
    assert "app" in activity["containers"] and activity["elapsed_s"] > 0
    assert doc["raw"]["samples"], "the native readings are kept alongside"


def test_a_failing_activity_read_never_fails_the_measurement(monkeypatch, capsys):
    def boom(*_args, **_kwargs):
        raise RuntimeError("no docker")
    monkeypatch.setattr(host_activity, "CONTAINER_LISTER", boom)
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps({"source": "simulated", "window_s": 0.2, "sample_rate_hz": 10})))
    assert measure.main() == 0
    doc = json.loads(capsys.readouterr().out)
    assert doc["result"]["measurement_outcome"] == "valid"


def test_elsewhere_the_native_format_is_unchanged(monkeypatch, capsys):
    monkeypatch.setattr(measure.host_checks, "VCGENCMD_PRESENT", lambda: False)
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps({"source": "simulated", "window_s": 0.2, "sample_rate_hz": 10})))
    assert measure.main() == 0
    raw = json.loads(capsys.readouterr().out)["raw"]
    assert not (isinstance(raw, dict) and "host_activity" in raw)


def test_the_cgroup_is_found_through_the_container_process_when_not_at_the_usual_path(tmp_path, monkeypatch):
    monkeypatch.setattr(host_activity, "ROOT", str(tmp_path))
    monkeypatch.setattr(host_activity, "_CGROUP_CACHE", {})
    monkeypatch.setattr(host_activity, "CONTAINER_PID", lambda cid: 4242)
    write(tmp_path, "/proc/4242/cgroup", "0::/kubepods/pod1/c1\n")
    write(tmp_path, "/sys/fs/cgroup/kubepods/pod1/c1/cpu.stat", "usage_usec 7\nuser_usec 5\nsystem_usec 2\n")
    snap = host_activity.snapshot({"db": "c" * 64})
    assert snap["containers"]["db"]["usage_usec"] == 7
