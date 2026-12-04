import json
import pathlib

import pytest
from jsonschema import Draft202012Validator

from verdeflow_collector import CodeCarbonSource, Pi5PmicSource, PowerJoularSource, RaplSource, UtilizationTdpSource, bundle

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


# -- Raspberry Pi 5 PMIC (fixture: real vcgencmd pmic_read_adc output) -----------

PMIC_OUTPUT = """\
     3V7_WL_SW_A current(0)=0.00390372A
     3V3_SYS_A current(1)=0.05078080A
     1V8_SYS_A current(2)=0.17176680A
     DDR_VDD2_A current(3)=0.02049900A
     DDR_VDDQ_A current(4)=0.00000000A
     1V1_SYS_A current(5)=0.18738720A
     0V8_SW_A current(6)=0.34698960A
     VDD_CORE_A current(7)=0.73250000A
     3V7_WL_SW_V volt(8)=3.74615200V
     3V3_SYS_V volt(9)=3.31264600V
     1V8_SYS_V volt(10)=1.79904400V
     DDR_VDD2_V volt(11)=1.11050000V
     DDR_VDDQ_V volt(12)=0.60536600V
     1V1_SYS_V volt(13)=1.10586000V
     0V8_SW_V volt(14)=0.80073200V
     VDD_CORE_V volt(15)=0.72000000V
     EXT5V_V volt(24)=5.15264000V
"""


def test_pmic_parse_pairs_rails_and_sums_v_times_a():
    from verdeflow_collector.sources import parse_pmic_adc, pmic_total_w

    rails = parse_pmic_adc(PMIC_OUTPUT)
    assert rails["VDD_CORE"] == {"A": 0.7325, "V": 0.72}
    assert "A" not in rails["EXT5V"]  # an input voltage only: not summed
    expected = sum(r["A"] * r["V"] for r in rails.values() if "A" in r)
    assert pmic_total_w(rails) == pytest.approx(expected)
    assert pmic_total_w(rails) == pytest.approx(1.527, abs=0.001)


def test_pmic_source_is_hardware_measured_dc_rail_power(canonical_validator):
    source = Pi5PmicSource(reader=lambda: PMIC_OUTPUT)
    readings = source.acquire(duration_s=0.05, sample_rate_hz=100)
    assert len(readings) >= 2 and len(source.rails) == len(readings)
    cap = source.capability()
    assert (cap["measurement_class"], cap["observable"], cap["boundary"]) == ("hardware_measured", "power", "dc_rail")
    b = bundle(source, readings)
    assert not list(canonical_validator.iter_errors(b["canonical_samples"]))


def test_pmic_source_refuses_output_without_rails():
    with pytest.raises(RuntimeError, match="no rail readings"):
        Pi5PmicSource(reader=lambda: "error=1 error_msg=\"Command not registered\"").read_once()


# -- PowerJoular (CSV fixture) ----------------------------------------------------

def test_powerjoular_csv_uses_total_power_one_row_per_second(canonical_validator):
    from verdeflow_collector.sources import parse_powerjoular_csv

    csv = "Date,CPU Utilization,Total Power,CPU Power\n" \
          "2026-12-04 10:00:01,0.12,2.31,2.31\n2026-12-04 10:00:02,0.40,3.05,3.05\n"
    values = parse_powerjoular_csv(csv)
    assert values == [2.31, 3.05]
    source = PowerJoularSource()
    readings = source.readings_from(values)
    assert readings == [(1.0, 2.31), (2.0, 3.05)]
    assert source.capability()["measurement_class"] == "software_estimated"
    b = bundle(source, readings, t0_utc="2026-12-04T10:00:00Z")
    assert not list(canonical_validator.iter_errors(b["canonical_samples"]))


def test_powerjoular_csv_without_a_power_column_is_refused():
    from verdeflow_collector.sources import parse_powerjoular_csv

    with pytest.raises(ValueError, match="no power column"):
        parse_powerjoular_csv("Date,Something\n1,2\n")
