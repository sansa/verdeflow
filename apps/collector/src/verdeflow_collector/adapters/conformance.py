"""Conformance checks every meter adapter must pass (issue #33).

check_bundle() inspects one finalize() bundle against the contract: identity,
calibration, retained native evidence, allowed units, declared channels,
non-fabricated samples, an honest acquisition verdict, and a matching digest.
run_fixture() drives an adapter through a recorded fixture and also compares the
outcome with the fixture's declared expectation. Schema validation of the
canonical stream (canonical_sample.schema.json) is done by the test suite, which
has jsonschema; this module has no third-party dependencies.
"""
from typing import Callable, List, Optional

from .contract import ALLOWED_UNITS, OUTCOMES, AdapterError, MeterAdapter, digest, run_acquisition

REQUIRED_IDENTITY = ("adapter", "adapter_version", "model", "device_id", "contract_version")
REQUIRED_CAPABILITY = ("measurement_class", "observable", "boundary", "clock", "channels")


def check_bundle(bundle: dict) -> List[str]:
    """Contract violations in a finalize() bundle; an empty list means it conforms."""
    v: List[str] = []
    for key in MeterAdapter.BUNDLE_KEYS:
        if key not in bundle:
            v.append(f"bundle is missing {key!r}")
    if v:
        return v

    identity = bundle["identity"] or {}
    for key in REQUIRED_IDENTITY:
        if not identity.get(key):
            v.append(f"identity.{key} is missing")

    capability = bundle["capability"] or {}
    for key in REQUIRED_CAPABILITY:
        if key not in capability:
            v.append(f"capability.{key} is missing")

    calibration = bundle["calibration"] or {}
    if calibration.get("status") not in ("uncalibrated", "factory", "calibrated", "not_applicable"):
        v.append("calibration.status is missing or unknown")
    if calibration.get("status") != "calibrated" and capability.get("measurement_class") == "hardware_measured" \
            and capability.get("accuracy_class"):
        v.append("an accuracy class is declared without a calibration")

    if not isinstance(bundle["native"], dict) or not bundle["native"]:
        v.append("native evidence is not retained")

    acquisition = bundle["acquisition"] or {}
    outcome = acquisition.get("outcome")
    if outcome not in OUTCOMES:
        v.append(f"acquisition.outcome {outcome!r} is not one of {OUTCOMES}")
    if acquisition.get("failure") and outcome != "failed":
        v.append("an acquisition with a failure is not reported as failed")
    if acquisition.get("flags") and outcome == "success":
        v.append("a flagged acquisition is reported as success")
    expected, collected = acquisition.get("expected_samples"), acquisition.get("collected_samples")
    if outcome == "success" and (expected is None or collected is None or collected < expected):
        v.append("success with fewer samples than expected")
    if acquisition.get("coverage_fraction", 0) > 1:
        v.append("coverage above 1")

    canonical = bundle["canonical_samples"]
    if canonical is None:
        if outcome != "failed":
            v.append("no canonical samples, but the acquisition is not failed")
        if bundle["canonical_digest"] is not None:
            v.append("a canonical digest without canonical samples")
        return v

    stream = canonical.get("stream", {})
    for key in ("measurement_class", "observable", "boundary"):
        if stream.get(key) != capability.get(key):
            v.append(f"stream.{key} {stream.get(key)!r} differs from capability {capability.get(key)!r}")
    source = stream.get("source") or {}
    for key in ("adapter", "adapter_version"):
        if not source.get(key):
            v.append(f"stream.source.{key} is missing (provenance)")
    declared = {c["id"]: c for c in stream.get("channels", [])}
    for channel in declared.values():
        if channel.get("unit") not in ALLOWED_UNITS.get(channel.get("quantity"), set()):
            v.append(f"channel {channel.get('id')!r} unit {channel.get('unit')!r} is not a {channel.get('quantity')} unit")
    last_t = {}
    for i, sample in enumerate(canonical.get("samples", [])):
        channel = declared.get(sample.get("channel"))
        if channel is None:
            v.append(f"sample {i} uses undeclared channel {sample.get('channel')!r}")
            continue
        if sample.get("quantity") != channel["quantity"] or sample.get("unit") != channel["unit"]:
            v.append(f"sample {i} quantity/unit differ from channel {channel['id']!r}")
        if sample.get("value") is None:
            v.append(f"sample {i} has no value (missing data must be a gap, not a row)")
        if sample.get("t", -1) < 0:
            v.append(f"sample {i} has a negative time")
        if sample.get("t") is not None and sample["t"] < last_t.get(sample.get("channel"), float("-inf")) \
                and "clock_anomaly" not in acquisition.get("flags", []):
            v.append(f"sample {i} goes back in time without a clock_anomaly flag")
        last_t[sample.get("channel")] = max(last_t.get(sample.get("channel"), float("-inf")), sample.get("t", 0))
    failure = acquisition.get("failure") or {}
    if failure.get("at_s") is not None:
        late = [s for s in canonical.get("samples", []) if s.get("t", 0) > failure["at_s"] + 1e-9]
        if late:
            v.append("samples after the failure point (fabricated data)")
    if bundle["canonical_digest"] != digest(canonical):
        v.append("canonical_digest does not match the canonical samples")
    return v


def check_renormalization(bundle: dict, normalize: Callable[[dict], dict]) -> List[str]:
    """The sealed native evidence must re-normalize to the same canonical stream."""
    if bundle.get("canonical_samples") is None:
        return []
    again = normalize(bundle["native"])["canonical"]
    return [] if digest(again) == bundle["canonical_digest"] else ["re-normalizing the native evidence gives different samples"]


def run_fixture(make_adapter: Callable[[dict], MeterAdapter], make_config: Callable[[dict], object], fixture: dict,
                normalize: Optional[Callable[[dict], dict]] = None) -> dict:
    """Run one recorded fixture through an adapter. Returns the bundle, contract
    violations, and mismatches against the fixture's `expect` block
    ({outcome, flags, failure_kind})."""
    adapter = make_adapter(fixture)
    bundle = run_acquisition(adapter, make_config(fixture))
    violations = check_bundle(bundle)
    if normalize is not None:
        violations += check_renormalization(bundle, normalize)

    expect = fixture.get("expect", {})
    acquisition = bundle["acquisition"]
    mismatches = []
    if "outcome" in expect and acquisition["outcome"] != expect["outcome"]:
        mismatches.append(f"outcome {acquisition['outcome']!r}, expected {expect['outcome']!r}")
    if "flags" in expect and sorted(acquisition["flags"]) != sorted(expect["flags"]):
        mismatches.append(f"flags {acquisition['flags']}, expected {sorted(expect['flags'])}")
    if "failure_kind" in expect and (acquisition.get("failure") or {}).get("kind") != expect["failure_kind"]:
        mismatches.append(f"failure {(acquisition.get('failure') or {}).get('kind')!r}, expected {expect['failure_kind']!r}")
    if "collected_samples" in expect and acquisition["collected_samples"] != expect["collected_samples"]:
        mismatches.append(f"collected {acquisition['collected_samples']}, expected {expect['collected_samples']}")
    return {"bundle": bundle, "violations": violations, "mismatches": mismatches}


__all__ = ["check_bundle", "check_renormalization", "run_fixture", "AdapterError"]
