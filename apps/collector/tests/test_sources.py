import json
import pathlib

import pytest
from jsonschema import Draft202012Validator

from verdeflow_collector import CodeCarbonSource, RaplSource, UtilizationTdpSource, bundle

REPO = pathlib.Path(__file__).resolve().parents[3]
CANONICAL_SCHEMA = REPO / "schemas" / "v0.1" / "canonical_sample.schema.json"


@pytest.fixture(scope="module")
def canonical_validator():
    return Draft202012Validator(json.loads(CANONICAL_SCHEMA.read_text()))


# -- RAPL (energy counter, fixture-tested; no hardware here) ----------------------

def test_rapl_capability_is_a_software_estimated_energy_counter():
    cap = RaplSource().capability()
    assert cap["measurement_class"] == "software_estimated"
    assert cap["observable"] == "energy_counter"
    assert cap["boundary"] == "component_rapl"
    assert "counter" in cap


def test_rapl_normalizes_microjoule_readings_to_joule_energy_samples(canonical_validator):
    source = RaplSource()
    readings = [(0.0, 1_000_000), (1.0, 1_010_000), (2.0, 1_025_000)]  # microjoules
    samples = source.normalize(readings)
    assert [s["value"] for s in samples] == [1.0, 1.01, 1.025]
    assert all(s["quantity"] == "energy" and s["unit"] == "J" for s in samples)

    b = bundle(source, readings, t0_utc="2026-12-01T00:00:00Z")
    assert not list(canonical_validator.iter_errors(b["canonical_samples"]))
    assert b["acquisition"]["outcome"] == "success"
    # the analysis worker takes counter deltas: 1.025 - 1.000 = 0.025 J over the window
    assert samples[-1]["value"] - samples[0]["value"] == pytest.approx(0.025)


def test_rapl_acquire_uses_an_injected_reader():
    seq = iter([5, 7, 9, 11])
    source = RaplSource(reader=lambda: next(seq))
    readings = source.acquire(duration_s=0.0, sample_rate_hz=1000.0)  # duration 0 -> single read
    assert readings[0][1] == 5


# -- Utilization / TDP estimator (portable) ---------------------------------------

def test_utilization_power_model():
    source = UtilizationTdpSource(tdp_w=28.0, cores=8)
    assert source.power_w(8.0) == pytest.approx(28.0)   # all cores busy -> full TDP
    assert source.power_w(1.0) == pytest.approx(3.5)     # one core busy -> TDP / cores
    assert source.power_w(0.0) == pytest.approx(0.0)


def test_utilization_normalizes_cores_used_to_power_samples(canonical_validator):
    source = UtilizationTdpSource(tdp_w=28.0, cores=8)
    readings = [(0.0, 0.5), (1.0, 1.0), (2.0, 2.0)]  # cores used
    samples = source.normalize(readings)
    assert [s["value"] for s in samples] == [1.75, 3.5, 7.0]
    assert all(s["quantity"] == "power" and s["unit"] == "W" for s in samples)

    b = bundle(source, readings, t0_utc="2026-12-01T00:00:00Z")
    assert b["canonical_samples"]["stream"]["measurement_class"] == "software_estimated"
    assert not list(canonical_validator.iter_errors(b["canonical_samples"]))


def test_utilization_rejects_bad_config():
    with pytest.raises(ValueError):
        UtilizationTdpSource(tdp_w=0, cores=8)
    with pytest.raises(ValueError):
        UtilizationTdpSource(tdp_w=28, cores=0)


# -- CodeCarbon (host energy counter; measure_fn injected so no heavy dep here) ----

def test_codecarbon_capability_is_a_software_estimated_energy_counter():
    cap = CodeCarbonSource().capability()
    assert cap["measurement_class"] == "software_estimated"
    assert cap["observable"] == "energy_counter"
    assert cap["boundary"] == "other"
    assert "counter" in cap


def test_codecarbon_presents_window_energy_as_a_monotonic_counter(canonical_validator):
    # Inject a reader that reports 42 J of host energy over the window.
    source = CodeCarbonSource(measure_fn=lambda duration_s: 42.0)
    readings = source.acquire(duration_s=5.0)
    assert readings == [(0.0, 0.0), (5.0, 42.0)]

    b = bundle(source, readings, t0_utc="2026-12-01T00:00:00Z")
    assert not list(canonical_validator.iter_errors(b["canonical_samples"]))
    assert b["acquisition"]["outcome"] == "success"
    samples = b["canonical_samples"]["samples"]
    # the analysis worker derives energy from the counter delta: 42 - 0 = 42 J
    assert samples[-1]["value"] - samples[0]["value"] == pytest.approx(42.0)


def test_codecarbon_clamps_negative_energy_to_zero():
    source = CodeCarbonSource(measure_fn=lambda duration_s: -3.0)
    readings = source.acquire(duration_s=2.0)
    assert readings[-1][1] == 0.0


def test_the_stream_origin_is_when_acquisition_started_with_sub_second_precision():
    import datetime
    import time

    from verdeflow_collector import RaplSource, bundle

    counter = iter(range(1_000_000, 2_000_000, 1000))
    source = RaplSource(reader=lambda: next(counter))
    before = datetime.datetime.now(datetime.timezone.utc)
    readings = source.acquire(duration_s=0.3, sample_rate_hz=10)
    time.sleep(0.2)  # bundling later must not move the origin
    t0 = bundle(source, readings)["canonical_samples"]["stream"]["t0_utc"]
    parsed = datetime.datetime.strptime(t0, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=datetime.timezone.utc)
    assert before <= parsed <= before + datetime.timedelta(seconds=0.1)
