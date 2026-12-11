"""`verdeflow-measure`: run one measurement for a run and print {canonical_samples,
result, acquisition} as JSON. Reads a spec from stdin:

    {"source": "utilization_tdp"|"rapl"|"codecarbon"|"ina260"|"pi5_pmic"|"powerjoular"|"simulated",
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

from . import host_activity, host_checks
from .collector import run_collection
from .scenarios import CollectorConfig
from .sources import (CodeCarbonSource, Pi5PmicSource, PowerJoularSource, RaplSource, UtilizationTdpSource, _digest,
                      _utc_now_iso, bundle)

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
        t0_utc = _utc_now_iso()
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

    return bundle(UtilizationTdpSource(tdp_w=tdp_w, cores=cores), readings, t0_utc=t0_utc)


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


# The Pi 5 PMIC reader (`vcgencmd pmic_read_adc`); tests replace it with a fixture.
PMIC_READER = None


def _measure_pi5_pmic(window_s: float, sample_rate_hz: float, config: dict) -> dict:
    source = Pi5PmicSource(channel_id=config.get("channel_id", "pmic-total"), reader=PMIC_READER)
    readings = source.acquire(duration_s=window_s, sample_rate_hz=min(float(sample_rate_hz), 10.0))
    b = bundle(source, readings)
    # Keep every rail's V and A as the native evidence, not only the total.
    b["raw"] = [{"t": t, "value": v, "rails": rails} for (t, v), rails in zip(readings, source.rails)]
    return b


def _measure_powerjoular(window_s: float, sample_rate_hz: float, config: dict) -> dict:
    source = PowerJoularSource(binary=config.get("binary", "powerjoular"),
                               channel_id=config.get("channel_id", "powerjoular-total"))
    readings = source.acquire(duration_s=window_s)
    return bundle(source, readings)


# Builds the live INA260 transport; tests replace it with a fake bus.
def INA260_TRANSPORT(i2c_bus: int, address: int):
    from .adapters.smbus_transport import SMBusTransport
    return SMBusTransport(i2c_bus, address)


def _measure_ina260(window_s: float, sample_rate_hz: float, config: dict) -> dict:
    """A real INA260 acquisition. The device connection and calibration come from
    the commissioned instrument in the registry (config.device / config.calibration),
    never from the manifest's own settings."""
    from .adapters import Calibration, INA260Adapter, INA260Config, INA260Target, run_acquisition

    device = config.get("device") or {}
    if "i2c_bus" not in device or "address" not in device:
        raise ValueError("the commissioned INA260 instrument has no connection (i2c_bus, address)")
    declared = config.get("calibration") or {}
    calibration = Calibration(**{k: declared[k] for k in ("status", "reference", "performed_at", "accuracy_class", "notes")
                                 if k in declared})
    target = INA260Target(i2c_bus=int(device["i2c_bus"]), address=int(device["address"]),
                          instrument_ref=config.get("instrument_ref"), channel_ref=config.get("channel_ref"),
                          clock_source=device.get("clock_source", "host_utc"), calibration=calibration)
    settings = INA260Config(
        sample_rate_hz=float(config.get("sample_rate_hz", sample_rate_hz)), duration_s=window_s,
        averaging=int(config.get("averaging", 1)),
        bus_conversion_time_us=int(config.get("bus_conversion_time_us", 1100)),
        current_conversion_time_us=int(config.get("current_conversion_time_us", 1100)),
        max_consecutive_timeouts=int(config.get("max_consecutive_timeouts", 3)),
    )
    bundle = run_acquisition(INA260Adapter(INA260_TRANSPORT(target.i2c_bus, target.address), target), settings)
    if bundle["canonical_samples"] is None:
        failure = bundle["acquisition"]["failure"] or {}
        raise RuntimeError(f"INA260 acquisition refused ({failure.get('kind')}): {failure.get('message')}")
    return {"canonical_samples": bundle["canonical_samples"], "canonical_digest": bundle["canonical_digest"],
            "acquisition": bundle["acquisition"], "raw": bundle["native"]}


def _measure_simulated(window_s: float, sample_rate_hz: float, config: dict) -> dict:
    cfg = CollectorConfig(sample_rate_hz=sample_rate_hz, duration_s=window_s,
                          power_w=float(config.get("power_w", 10.0)), fault=config.get("fault"))
    return run_collection(cfg)


def _apply_host_checks(b: dict, quiet_wait, throttle, activity=None) -> None:
    """Records the quiet-start wait, the throttling readings, and the host's CPU
    activity in the native evidence, and makes the acquisition partial if the
    wait or throttling disturbed the run. Activity is recorded, never judged."""
    acquisition = b.setdefault("acquisition", {"outcome": "success", "flags": []})
    flags = acquisition.setdefault("flags", [])
    reasons = []
    if throttle and throttle["reasons"]:
        flags.append("throttled")
        reasons.append("throttled: " + ", ".join(throttle["reasons"]))
    if isinstance(quiet_wait, dict) and quiet_wait.get("quiet") is False:
        flags.append("not_quiet")
        reasons.append(f"host not quiet after {quiet_wait.get('waited_s')} s")
    if reasons and acquisition.get("outcome") == "success":
        acquisition["outcome"] = "partial"  # shown, but not averaged into energy statistics
    # Only where the host checks already wrap the native readings (a Raspberry Pi,
    # or a quiet-start wait), so every other source's native format is unchanged.
    if quiet_wait is not None or throttle is not None:
        b["raw"] = {"samples": b.get("raw"), "quiet_wait": quiet_wait, "throttled": throttle,
                    "disturbed": reasons, "host_activity": activity}


def _activity_snapshot(start):
    """A host activity snapshot (the same containers as at the start), or None
    if reading fails: activity is evidence, never a reason to fail a run."""
    try:
        containers = host_activity.list_containers() if start is None else start["_containers"]
        snap = host_activity.snapshot(containers)
        snap["_containers"] = containers
        return snap
    except Exception:  # noqa: BLE001 — never fail the measurement over evidence
        return None


MEASURERS = {
    "utilization_tdp": _measure_utilization,
    "rapl": _measure_rapl,
    "codecarbon": _measure_codecarbon,
    "simulated": _measure_simulated,
    "ina260": _measure_ina260,
    "pi5_pmic": _measure_pi5_pmic,
    "powerjoular": _measure_powerjoular,
}


def main(argv=None) -> int:
    spec = json.loads(sys.stdin.read())
    source = spec.get("source", "simulated")
    window_s = float(spec.get("window_s", 5))
    sample_rate_hz = float(spec.get("sample_rate_hz", 5))
    config = dict(spec.get("config", {}))
    if source == "ina260":
        config.setdefault("channel_ref", spec.get("channel_ref"))

    measurer = MEASURERS.get(source)
    if measurer is None:
        print(json.dumps({"error": f"unknown source {source}"}), file=sys.stderr)
        return 2

    # On a Raspberry Pi, throttling just before or after (or during) the run
    # makes it partial; see host_checks.
    check_throttle = host_checks.vcgencmd_present()
    throttled_start = host_checks.read_throttled() if check_throttle else None
    # What the CPUs did during the window (per container, idle states); see host_activity.
    activity_start = _activity_snapshot(None)
    try:
        b = measurer(window_s, sample_rate_hz, config)
    except Exception as error:  # a missing optional dependency or a live-read failure
        print(json.dumps({"error": f"{source} measurement failed: {error}"}), file=sys.stderr)
        return 1
    activity_end = _activity_snapshot(activity_start)
    throttled_end = host_checks.read_throttled() if check_throttle else None
    activity = host_activity.record(activity_start, activity_end) if activity_start and activity_end else None
    _apply_host_checks(b, spec.get("quiet_wait"),
                       host_checks.throttle_record(throttled_start, throttled_end) if check_throttle else None,
                       activity)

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
