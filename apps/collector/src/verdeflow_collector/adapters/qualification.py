"""INA260 qualification on hardware (#34): summarize a capture, compare it with a
reference instrument, and build a qualification record. Pure functions over an
adapter bundle, so the bench procedure (scripts/ina260_bench.py,
doc/protocol/INA260_QUALIFICATION.md) is tested without hardware.
"""
import datetime
import statistics
from typing import Dict, List, Optional

from .contract import digest
from .ina260 import decode_bus_voltage_v, decode_current_a

QUALIFICATION_FORMAT = "verdeflow.ina260.qualification"
QUALIFICATION_VERSION = "1.0.0"


def _percentile(values: List[float], q: float) -> Optional[float]:
    if not values:
        return None
    ordered = sorted(values)
    index = min(int(round(q * (len(ordered) - 1))), len(ordered) - 1)
    return ordered[index]


def summarize(bundle: dict) -> dict:
    """Statistics of one capture: mean/stdev current, voltage, and v*i power,
    achieved rate, interval jitter, read latency, and the acquisition verdict."""
    native = bundle["native"]
    readings = [r for r in native.get("readings", []) if "error" not in r]
    settings = native.get("settings") or {}
    currents = [decode_current_a(r["current_raw"]) for r in readings]
    voltages = [decode_bus_voltage_v(r["bus_voltage_raw"]) for r in readings]
    powers = [v * i for v, i in zip(voltages, currents)]
    times = [r["t"] for r in readings]
    intervals = [b - a for a, b in zip(times, times[1:])]
    latencies = [r.get("latency_s", 0.0) for r in readings]
    span = (times[-1] - times[0]) if len(times) > 1 else 0.0

    def stats(values):
        if not values:
            return {"mean": None, "stdev": None, "min": None, "max": None}
        return {"mean": statistics.fmean(values), "stdev": statistics.pstdev(values) if len(values) > 1 else 0.0,
                "min": min(values), "max": max(values)}

    return {
        "readings": len(readings),
        "errors": len(native.get("readings", [])) - len(readings),
        "current_a": stats(currents),
        "voltage_v": stats(voltages),
        "power_w": stats(powers),
        "requested_rate_hz": settings.get("sample_rate_hz"),
        "achieved_rate_hz": (len(readings) - 1) / span if span > 0 else None,
        "interval_s": {"median": statistics.median(intervals) if intervals else None,
                       "p95": _percentile(intervals, 0.95), "max": max(intervals) if intervals else None},
        "latency_s": {"median": statistics.median(latencies) if latencies else None,
                      "p95": _percentile(latencies, 0.95), "max": max(latencies) if latencies else None},
        "acquisition": bundle["acquisition"],
    }


def compare(summary: dict, reference: Dict[str, float], tolerance_pct: float) -> dict:
    """Compare mean current/voltage/power with reference readings taken at the
    same time (e.g. a bench DMM). Each quantity passes when its relative error is
    within tolerance_pct. Only quantities with a reference are judged."""
    checks = {}
    for quantity, key in (("current_a", "current_a"), ("voltage_v", "voltage_v"), ("power_w", "power_w")):
        if reference.get(key) is None:
            continue
        expected = float(reference[key])
        measured = summary[quantity]["mean"]
        error_pct = None if measured is None or expected == 0 else (measured - expected) / abs(expected) * 100.0
        checks[quantity] = {"reference": expected, "measured": measured, "error_pct": error_pct,
                            "pass": error_pct is not None and abs(error_pct) <= tolerance_pct}
    acquisition_ok = summary["acquisition"]["outcome"] == "success"
    return {"tolerance_pct": tolerance_pct, "checks": checks, "acquisition_ok": acquisition_ok,
            "pass": bool(checks) and acquisition_ok and all(c["pass"] for c in checks.values())}


def record(bundle: dict, summary: dict, *, step: str, operator: Optional[str] = None,
           reference: Optional[dict] = None, verdict: Optional[dict] = None, notes: Optional[str] = None) -> dict:
    """A qualification record for one step of the procedure. Keeps the native
    recording, so every figure can be re-derived and audited."""
    return {
        "format": QUALIFICATION_FORMAT, "format_version": QUALIFICATION_VERSION,
        "step": step,
        "recorded_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "operator": operator,
        "identity": bundle["identity"],
        "calibration": bundle["calibration"],
        "reference": reference,
        "summary": summary,
        "verdict": verdict,
        "notes": notes,
        "native": bundle["native"],
        "canonical_digest": bundle["canonical_digest"] or (digest(bundle["canonical_samples"]) if bundle.get("canonical_samples") else None),
    }
