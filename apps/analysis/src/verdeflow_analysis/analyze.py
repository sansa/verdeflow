"""Produce a versioned, provenance-bearing energy result from canonical samples.

Output conforms to schemas/v0.1/result.schema.json. The analysis records its
method and version, the input digest, time window, units (joules/watts), the
integration method, and an output digest, and classifies the measurement as
valid, partial, or failed without ever reporting a fabricated energy.
"""
import datetime
import hashlib
import json
from typing import List, Optional

from . import energy

ANALYSIS_METHOD = "energy-v0.1"
# 0.2.0: gaps are excluded from integration and coverage; clipped samples and the
# collector's acquisition verdict cap the outcome (meter adapter contract, #33).
ANALYSIS_VERSION = "0.2.0"
PROTOCOL_VERSION = "v0.1"
SCHEMA_VERSION = "0.1.0"


def _canonical_digest(value) -> str:
    return "sha256:" + hashlib.sha256(
        json.dumps(value, sort_keys=True, separators=(",", ":")).encode()
    ).hexdigest()


def _iso(dt: datetime.datetime) -> str:
    return dt.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _parse_utc(value: str) -> datetime.datetime:
    return datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))


def _capability_descriptor(stream: dict) -> dict:
    descriptor = {
        "measurement_class": stream["measurement_class"],
        "observable": stream["observable"],
        "boundary": stream["boundary"],
        "clock": stream["clock"],
        "channels": stream["channels"],
    }
    if stream["observable"] == "energy_counter" and stream.get("counter"):
        descriptor["counter"] = stream["counter"]
    return descriptor


def analyze(
    doc: dict,
    *,
    run_id: str,
    attempt_id: str,
    window_s: Optional[float] = None,
    raw_artifact_digests: Optional[List[str]] = None,
    canonical_artifact_digest: Optional[str] = None,
    acquisition: Optional[dict] = None,
) -> dict:
    """Analyze a canonical sample document into a result dict (result.schema.json).

    `acquisition` is the collector's verdict ({outcome, flags, failure}). The
    result is never better than it: a failed acquisition is a failed
    measurement with no energy, and a partial one is at least partial."""
    stream = doc["stream"]
    clock_ok = energy.timestamps_monotonic(doc)
    gross = energy.gross_energy_joules(doc) if clock_ok else None
    span = energy.covered_span_seconds(doc)
    duration = window_s if window_s is not None else span

    quality_flags = []
    if not clock_ok:
        quality_flags.append("clock_unaligned")
    if any(s.get("quality") == "suspect" for s in doc["samples"]):
        quality_flags.append("suspect_span")
    if any(s.get("quality") == "clipped" for s in doc["samples"]):
        quality_flags.append("clipped")
    quality_flags += [ACQUISITION_FLAGS[f] for f in (acquisition or {}).get("flags", []) if f in ACQUISITION_FLAGS]

    coverage, outcome, mean_power = _classify(gross, span, duration, quality_flags)
    acquisition_outcome = (acquisition or {}).get("outcome")
    if acquisition_outcome == "failed":
        outcome, gross, mean_power = "failed", None, None
    elif acquisition_outcome == "partial" and outcome == "valid":
        outcome, mean_power = "partial", None

    t0 = _parse_utc(stream["t0_utc"])
    result = {
        "schema_version": SCHEMA_VERSION,
        "protocol_version": PROTOCOL_VERSION,
        "measurement_outcome": outcome,
        "measurement_class": stream["measurement_class"],
        "observable": stream["observable"],
        "boundary": stream["boundary"],
        "window": {
            "start_utc": _iso(t0),
            "end_utc": _iso(t0 + datetime.timedelta(seconds=duration or 0)),
            "duration_s": duration if duration and duration > 0 else 1,
        },
        "gross_energy_j": gross,
        "mean_power_w": mean_power,
        "coverage": coverage,
        "quality_flags": sorted(set(quality_flags)),
        "provenance": {
            "run_id": run_id,
            "attempt_id": attempt_id,
            "raw_artifact_digests": raw_artifact_digests or [],
            "canonical_artifact_digest": canonical_artifact_digest,
            "canonical_sample_schema_version": doc.get("schema_version", SCHEMA_VERSION),
            "analysis_method": ANALYSIS_METHOD,
            "analysis_version": ANALYSIS_VERSION,
            "capability_descriptor": _capability_descriptor(stream),
        },
    }
    source = stream.get("source") or {}
    for key in ("adapter", "adapter_version"):
        if source.get(key):
            result["provenance"][key] = source[key]
    if acquisition:
        result["acquisition"] = {"outcome": acquisition_outcome,
                                 "failure_kind": (acquisition.get("failure") or {}).get("kind"),
                                 "flags": sorted(set(acquisition.get("flags", [])))}
    if outcome != "failed":
        method = "counter_delta" if stream["observable"] == "energy_counter" else "trapezoid_over_timestamps"
        result["derivation"] = {"method": method, "method_version": ANALYSIS_VERSION}
    return result


# Collector acquisition flags that map onto result quality flags. Gaps and
# timeouts need no flag here: they already reduce coverage.
ACQUISITION_FLAGS = {"clipped": "clipped", "clock_anomaly": "clock_unaligned", "read_latency": "suspect_span",
                     "malformed_sample": "suspect_span"}


def _classify(gross, span, duration, quality_flags):
    if gross is None or span <= 0:
        return {"known": False, "fraction": None}, "failed", None

    if duration and duration > 0:
        fraction = min(span / duration, 1.0)
    else:
        fraction = 1.0
    coverage = {"known": True, "fraction": fraction}

    if fraction < 1.0 or "suspect_span" in quality_flags or "clipped" in quality_flags:
        return coverage, "partial", None

    mean_power = gross / span if span > 0 else None
    return coverage, "valid", mean_power


def output_digest(result: dict) -> str:
    """Content digest of a result, so a recomputation is attributable and a new
    analysis version is a distinct artifact rather than an overwrite."""
    return _canonical_digest(result)
