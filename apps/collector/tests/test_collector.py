import json
import pathlib

import pytest
from jsonschema import Draft202012Validator

from verdeflow_collector import CollectorConfig, CollectorError, SimulatedCollector, run_collection

REPO = pathlib.Path(__file__).resolve().parents[3]
CANONICAL_SCHEMA = REPO / "schemas" / "v0.1" / "canonical_sample.schema.json"


@pytest.fixture(scope="module")
def canonical_validator():
    return Draft202012Validator(json.loads(CANONICAL_SCHEMA.read_text()))


def cfg(**kw):
    base = dict(sample_rate_hz=1.0, duration_s=10.0, power_w=10.0)
    base.update(kw)
    return CollectorConfig(**base)


def test_clean_run_emits_schema_valid_simulated_samples(canonical_validator):
    bundle = run_collection(cfg())
    canonical = bundle["canonical_samples"]

    assert not list(canonical_validator.iter_errors(canonical))
    assert canonical["stream"]["measurement_class"] == "simulated"  # never physical
    sample = canonical["samples"][0]
    assert sample["unit"] == "W" and sample["quantity"] == "power"
    assert sample["channel"] == "ch_p" and sample["quality"] == "ok"
    assert bundle["acquisition"]["outcome"] == "success"
    assert bundle["acquisition"]["coverage_fraction"] == 1.0


def test_capability_descriptor_declares_simulated_class():
    assert SimulatedCollector().discover()["measurement_class"] == "simulated"


def test_lifecycle_is_enforced():
    collector = SimulatedCollector()
    with pytest.raises(CollectorError):
        collector.start()  # cannot start before prepare
    collector.prepare(cfg())
    with pytest.raises(CollectorError):
        collector.finalize()  # cannot finalize before stop


@pytest.mark.parametrize("fault,expected_outcome,expected_flag", [
    ("missing_samples", "partial", "missing_samples"),
    ("clock_drift", "partial", "clock_drift"),
    ("malformed", "partial", "malformed_sample"),
])
def test_faults_are_reported_honestly_with_schema_valid_output(fault, expected_outcome, expected_flag, canonical_validator):
    bundle = run_collection(cfg(fault=fault))
    assert bundle["acquisition"]["outcome"] == expected_outcome
    assert expected_flag in bundle["acquisition"]["flags"]
    # canonical output stays schema-valid even when the measurement is degraded
    assert not list(canonical_validator.iter_errors(bundle["canonical_samples"]))
    # raw output remains available
    assert bundle["raw"]


def test_clock_drift_marks_the_stream_unalignable():
    bundle = run_collection(cfg(fault="clock_drift"))
    assert bundle["canonical_samples"]["stream"]["clock"]["alignable"] is False


def test_malformed_reading_is_kept_in_raw_but_excluded_from_canonical():
    bundle = run_collection(cfg(fault="malformed"))
    assert any(row["power_w"] is None for row in bundle["raw"])  # raw retains garbage
    assert all(s["value"] is not None for s in bundle["canonical_samples"]["samples"])


def test_disconnect_fails_but_preserves_partial_raw_and_failure_metadata(canonical_validator):
    bundle = run_collection(cfg(fault="disconnect"))
    acq = bundle["acquisition"]
    assert acq["outcome"] == "failed"
    assert acq["failure"]["kind"] == "disconnect"
    assert acq["failure"]["at_s"] > 0
    assert 0 < acq["collected_samples"] < acq["expected_samples"]  # partial raw survived
    assert bundle["raw"]
    assert not list(canonical_validator.iter_errors(bundle["canonical_samples"]))
