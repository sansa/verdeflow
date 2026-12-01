import json
import pathlib

import pytest
from jsonschema import Draft202012Validator
from referencing import Registry, Resource

from verdeflow_analysis import analyze
from verdeflow_collector import CollectorConfig, SimulatedCollector
from verdeflow_collector.adapters import INA260Adapter, INA260Config, INA260Target, InvalidUnits, RecordedTransport
from verdeflow_collector.adapters.conformance import check_bundle, run_fixture
from verdeflow_collector.adapters.ina260 import normalize

REPO = pathlib.Path(__file__).resolve().parents[3]
SCHEMAS = REPO / "schemas" / "v0.1"
FIXTURES = pathlib.Path(__file__).resolve().parents[1] / "conformance" / "ina260"
RUNNABLE = sorted(p for p in FIXTURES.glob("*.json") if p.stem != "invalid_units")


def load(path):
    return json.loads(path.read_text())


@pytest.fixture(scope="module")
def validators():
    names = ["canonical_sample.schema.json", "capability_descriptor.schema.json"]
    schemas = {n: load(SCHEMAS / n) for n in names}
    native = load(SCHEMAS / "native" / "ina260_recording-1.0.0.schema.json")
    registry = Registry().with_resources([(s["$id"], Resource.from_contents(s)) for s in [*schemas.values(), native]])
    return {
        "canonical": Draft202012Validator(schemas["canonical_sample.schema.json"], registry=registry),
        "capability": Draft202012Validator(schemas["capability_descriptor.schema.json"], registry=registry),
        "native": Draft202012Validator(native, registry=registry),
    }


def make_adapter(fixture):
    device = fixture["device"]
    target = INA260Target(i2c_bus=device["i2c_bus"], address=device["address"],
                          instrument_ref=device.get("instrument_ref"), channel_ref=device.get("channel_ref"))
    return INA260Adapter(RecordedTransport(fixture), target)


def make_config(fixture):
    s = fixture["settings"]
    return INA260Config(sample_rate_hz=s["sample_rate_hz"], duration_s=s["duration_s"], averaging=s["averaging"],
                        bus_conversion_time_us=s["bus_conversion_time_us"],
                        current_conversion_time_us=s["current_conversion_time_us"],
                        max_consecutive_timeouts=s["max_consecutive_timeouts"])


@pytest.mark.parametrize("path", RUNNABLE, ids=lambda p: p.stem)
def test_ina260_fixture_conforms_and_meets_its_expectation(path, validators):
    fixture = load(path)
    outcome = run_fixture(make_adapter, make_config, fixture, normalize=normalize)
    assert outcome["violations"] == []
    assert outcome["mismatches"] == []

    bundle = outcome["bundle"]
    assert not list(validators["native"].iter_errors({k: v for k, v in fixture.items() if k != "expect"})), \
        "the fixture is a valid native recording"
    if bundle["canonical_samples"] is not None:
        assert not list(validators["canonical"].iter_errors(bundle["canonical_samples"]))
        assert not list(validators["native"].iter_errors(bundle["native"]))
    capability = {k: v for k, v in bundle["capability"].items() if v is not None or k == "accuracy_class"}
    assert not list(validators["capability"].iter_errors(capability))


@pytest.mark.parametrize("path", [p for p in RUNNABLE if "energy_j" in load(p)["expect"]], ids=lambda p: p.stem)
def test_analysis_derives_the_expected_energy(path):
    fixture = load(path)
    bundle = run_fixture(make_adapter, make_config, fixture)["bundle"]
    result = analyze(bundle["canonical_samples"], run_id="r", attempt_id="a", window_s=fixture["settings"]["duration_s"])
    assert result["measurement_outcome"] == "valid"
    assert result["measurement_class"] == "hardware_measured"
    assert result["gross_energy_j"] == pytest.approx(fixture["expect"]["energy_j"], abs=1e-6)


@pytest.mark.parametrize("path", [p for p in RUNNABLE if p.stem != "device_mismatch"], ids=lambda p: p.stem)
def test_the_result_is_never_better_than_the_acquisition(path):
    fixture = load(path)
    bundle = run_fixture(make_adapter, make_config, fixture)["bundle"]
    result = analyze(bundle["canonical_samples"], run_id="r", attempt_id="a",
                     window_s=fixture["settings"]["duration_s"], acquisition=bundle["acquisition"])
    expected = {"success": "valid", "partial": "partial", "failed": "failed"}[bundle["acquisition"]["outcome"]]
    assert result["measurement_outcome"] == expected
    if expected == "failed":
        assert result["gross_energy_j"] is None


def test_a_failed_capture_keeps_its_native_evidence_and_reports_no_energy():
    bundle = run_fixture(make_adapter, make_config, load(FIXTURES / "disconnect.json"))["bundle"]
    assert bundle["native"]["readings"][-1] == {"t": 1.2, "error": "disconnect"}
    assert bundle["native"]["failure"]["kind"] == "disconnect"
    assert all(s["t"] <= 1.2 for s in bundle["canonical_samples"]["samples"])


def test_a_refused_device_still_returns_a_complete_failed_bundle():
    bundle = run_fixture(make_adapter, make_config, load(FIXTURES / "device_mismatch.json"))["bundle"]
    assert bundle["canonical_samples"] is None
    assert bundle["native"]["device"]["manufacturer_id"] == 0x1234
    assert bundle["identity"]["device_id"] == "i2c-1:0x40"


def test_a_recording_with_the_wrong_units_is_rejected():
    fixture = load(FIXTURES / "invalid_units.json")
    with pytest.raises(InvalidUnits, match="current_a"):
        normalize(fixture)
    assert fixture["expect"]["normalize_error"] == InvalidUnits.kind


@pytest.mark.parametrize("fault", [None, "missing_samples", "clock_drift", "disconnect", "malformed"])
def test_the_simulated_collector_conforms_too(fault):
    # The contract must hold across divergent shapes: simulated power as well as hardware raw I-V.
    collector = SimulatedCollector()
    collector.prepare(CollectorConfig(sample_rate_hz=5, duration_s=2, power_w=4.0, fault=fault))
    collector.start()
    collector.collect()
    collector.stop()
    assert check_bundle(collector.finalize()) == []


def test_the_suite_catches_a_dishonest_bundle():
    bundle = run_fixture(make_adapter, make_config, load(FIXTURES / "missing_samples.json"))["bundle"]
    forged = json.loads(json.dumps(bundle))
    forged["acquisition"]["outcome"] = "success"                    # hides the gap
    forged["canonical_samples"]["samples"][0]["unit"] = "furlong"   # bad unit
    forged["native"] = None                                         # drops the evidence
    violations = check_bundle(forged)
    assert "a flagged acquisition is reported as success" in violations
    assert "success with fewer samples than expected" in violations
    assert "native evidence is not retained" in violations
    assert any("quantity/unit differ" in v for v in violations)
    assert "canonical_digest does not match the canonical samples" in violations
