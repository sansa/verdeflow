"""Run one simulated experiment end to end: a local command that executes a
manifest through preparation, warmup, measurement, cooldown, and teardown,
coordinating the collector, a sandboxed workload, and the analysis worker, and
emitting a run record (run_record.schema.json). A participant failure yields an
invalid or partial run with retained evidence, never a successful result.
"""
import datetime
import hashlib
import json
import uuid

from verdeflow_analysis import analyze
from verdeflow_collector import CollectorConfig, run_collection

from .environment import capture_environment
from .isolation import IsolationPolicy, ResourceLimits
from .workload import SimulatedWorkload

PHASES = ("prepare", "warmup", "measurement", "cooldown", "teardown")
_IDENTITY_NS = uuid.uuid5(uuid.NAMESPACE_URL, "verdeflow/run-identities")


def _now_utc() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _canonical_sha256(value) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def _default_policy(target: str) -> IsolationPolicy:
    # Explicit limits; only the target is reachable, so controller/meter are denied.
    return IsolationPolicy(ResourceLimits(
        cpu_cores=1.0, memory_mb=512, time_s=600.0,
        filesystem=("/workspace/",), network=(target,),
    ))


def orchestrate(manifest: dict, *, repetition_index: int = 0, attempt_sequence: int = 1,
                fault=None, workload_touch=None, captured_at_utc=None) -> dict:
    """Execute a manifest as a simulated experiment and return a result bundle
    containing the executed phases and a run_record."""
    captured_at_utc = captured_at_utc or _now_utc()
    method = manifest.get("method", {})
    window_s = float(method.get("measurement_window_s", 10))
    warmup_s = float(method.get("warmup_s", 0))
    cooldown_s = float(method.get("cooldown_s", 0))

    plan_id = manifest.get("plan_id", "plan")
    run_id = f"run-{uuid.uuid5(_IDENTITY_NS, f'{plan_id}:{repetition_index}')}"
    attempt_id = f"attempt-{uuid.uuid5(_IDENTITY_NS, f'{plan_id}:{repetition_index}:{attempt_sequence}')}"

    executed = []
    target = "target"

    # prepare
    executed.append("prepare")
    policy = _default_policy(target)
    workload = SimulatedWorkload(target=target, rps=_workload_rps(manifest), policy=policy)

    # warmup (excluded from the measurement window)
    executed.append("warmup")
    if warmup_s > 0:
        workload.run_guarded(warmup_s)

    # measurement: collector acquires while the workload drives load
    executed.append("measurement")
    bundle = run_collection(CollectorConfig(sample_rate_hz=1.0, duration_s=window_s, power_w=10.0, fault=fault))
    workload_outcome = workload.run_guarded(window_s, touch=workload_touch)
    result = analyze(bundle["canonical_samples"], run_id=run_id, attempt_id=attempt_id, window_s=window_s,
                     raw_artifact_digests=[bundle["canonical_digest"]],
                     canonical_artifact_digest=bundle["canonical_digest"])

    # cooldown, teardown
    executed.append("cooldown")
    executed.append("teardown")

    participant_failed = (bundle["acquisition"]["outcome"] == "failed") or (workload_outcome.status != "completed")
    attempt_state = "failed" if participant_failed else "succeeded"

    run_record = {
        "schema_version": "0.1.0",
        "protocol_version": "v0.1",
        "run": {"public_id": run_id, "repetition_index": repetition_index},
        "attempt": {"public_id": attempt_id, "sequence": attempt_sequence, "state": attempt_state},
        "manifest_ref": {
            "plan_id": plan_id,
            "revision": int(manifest.get("revision", 1)),
            "content_sha256": _canonical_sha256(manifest),
        },
        "lifecycle": {
            "submitted_at_utc": captured_at_utc,
            "started_at_utc": captured_at_utc,
            "ended_at_utc": captured_at_utc,
        },
        "workload_outcome": workload_outcome.to_record(),
        "measurement_results": [result],
        "environments": [
            capture_environment("control", captured_at_utc),
            capture_environment("collector", captured_at_utc),
        ],
        "artifacts": [
            {"digest": bundle["canonical_digest"], "type": "canonical_samples", "role": "collector", "sealed": True},
        ],
        "quality_flags": sorted(set(["simulated_run"] + bundle["acquisition"]["flags"])),
    }

    return {
        "phases": executed,
        "run_record": run_record,
        "isolation": policy.as_record(),
        "acquisition": bundle["acquisition"],
        "raw": bundle["raw"],  # evidence retained regardless of outcome
    }


def _workload_rps(manifest: dict) -> float:
    workload = manifest.get("workload", {})
    config = workload.get("config", {})
    return float(config.get("rps") or config.get("concurrency") or 1)
