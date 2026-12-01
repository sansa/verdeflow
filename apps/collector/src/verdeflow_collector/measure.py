"""`verdeflow-measure`: run one measurement for a run and print {canonical_samples,
result, acquisition} as JSON. Reads a spec from stdin:

    {"source": "utilization_tdp"|"rapl"|"codecarbon"|"simulated",
     "window_s": 5, "sample_rate_hz": 5, "run_id": "...", "attempt_id": "...",
     "channel_ref": "reg:channel/..." (optional), "config": { ... source-specific ... }}

When `channel_ref` is given (the commissioned channel the measurement is for), it
is stamped into the canonical stream's `source` provenance. `raw` carries the
native readings so the caller can seal them as evidence alongside the canonical
samples.

This is the subprocess the control plane invokes to execute a software-estimator
run. The sources are tagged measurement_class=software_estimated.
"""
import json
import os
import subprocess
import sys
import time

from verdeflow_analysis import analyze

from .collector import run_collection
from .scenarios import CollectorConfig
from .sources import CodeCarbonSource, RaplSource, UtilizationTdpSource, _digest, bundle

BUSY = "x=0\nwhile True: x = (x*x + 1) % 2147483647"


def _measure_utilization(window_s: float, sample_rate_hz: float, config: dict) -> dict:
    import psutil

    tdp_w = float(config.get("tdp_w", 28.0))
    cores = int(config.get("cores") or os.cpu_count() or 4)
    workers = int(config.get("workers", 2))

    procs = [subprocess.Popen([sys.executable, "-c", BUSY]) for _ in range(workers)]
    try:
        handles = [psutil.Process(p.pid) for p in procs]
        for h in handles:
            h.cpu_percent(None)  # prime
        dt = 1.0 / sample_rate_hz
        start = time.monotonic()
        readings = []
        while True:
            time.sleep(dt)
            t = time.monotonic() - start
            cores_used = sum(h.cpu_percent(None) for h in handles if h.is_running()) / 100.0
            readings.append((round(t, 6), cores_used))
            if t >= window_s:
                break
    finally:
        for p in procs:
            p.terminate()
        for p in procs:
            p.wait()

    return bundle(UtilizationTdpSource(tdp_w=tdp_w, cores=cores), readings)


def _measure_rapl(window_s: float, sample_rate_hz: float, config: dict) -> dict:
    source = RaplSource(
        zone_path=config.get("zone_path", "/sys/class/powercap/intel-rapl:0"),
        channel_id=config.get("channel_id", "rapl-package"),
        wrap_modulus=config.get("wrap_modulus"),
    )
    readings = source.acquire(duration_s=window_s, sample_rate_hz=sample_rate_hz)
    return bundle(source, readings)


def _measure_codecarbon(window_s: float, sample_rate_hz: float, config: dict) -> dict:
    source = CodeCarbonSource(country_iso_code=config.get("country_iso_code", "USA"))
    readings = source.acquire(duration_s=window_s)
    return bundle(source, readings)


def _measure_simulated(window_s: float, sample_rate_hz: float, config: dict) -> dict:
    cfg = CollectorConfig(sample_rate_hz=sample_rate_hz, duration_s=window_s,
                          power_w=float(config.get("power_w", 10.0)), fault=config.get("fault"))
    return run_collection(cfg)


MEASURERS = {
    "utilization_tdp": _measure_utilization,
    "rapl": _measure_rapl,
    "codecarbon": _measure_codecarbon,
    "simulated": _measure_simulated,
}


def main(argv=None) -> int:
    spec = json.loads(sys.stdin.read())
    source = spec.get("source", "simulated")
    window_s = float(spec.get("window_s", 5))
    sample_rate_hz = float(spec.get("sample_rate_hz", 5))
    config = spec.get("config", {})

    measurer = MEASURERS.get(source)
    if measurer is None:
        print(json.dumps({"error": f"unknown source {source}"}), file=sys.stderr)
        return 2

    try:
        b = measurer(window_s, sample_rate_hz, config)
    except Exception as error:  # a missing optional dependency or a live-read failure
        print(json.dumps({"error": f"{source} measurement failed: {error}"}), file=sys.stderr)
        return 1

    channel_ref = spec.get("channel_ref")
    if channel_ref:
        b["canonical_samples"]["stream"].setdefault("source", {})["channel_ref"] = channel_ref
        b["canonical_digest"] = _digest(b["canonical_samples"])

    result = analyze(b["canonical_samples"], run_id=spec.get("run_id", "run"),
                     attempt_id=spec.get("attempt_id", "attempt"), window_s=window_s,
                     canonical_artifact_digest=b.get("canonical_digest"), acquisition=b.get("acquisition"))
    json.dump({"canonical_samples": b["canonical_samples"], "result": result,
               "acquisition": b.get("acquisition"), "raw": b.get("raw")}, sys.stdout)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
