import json
import pathlib

import pytest
from jsonschema import Draft202012Validator
from referencing import Registry, Resource

from verdeflow_analysis import ANALYSIS_VERSION, analyze, output_digest

REPO = pathlib.Path(__file__).resolve().parents[3]
EXAMPLES = REPO / "schemas" / "v0.1" / "examples"
SCHEMAS = REPO / "schemas" / "v0.1"


@pytest.fixture(scope="module")
def result_validator():
    names = ["capability_descriptor.schema.json", "result.schema.json"]
    schemas = {n: json.loads((SCHEMAS / n).read_text()) for n in names}
    registry = Registry().with_resources([(s["$id"], Resource.from_contents(s)) for s in schemas.values()])
    return Draft202012Validator(schemas["result.schema.json"], registry=registry)


# Each worked trace from the protocol (#3): (name, intended window s, outcome, gross J)
WORKED_TRACES = [
    ("valid_hw_raw_iv", 4, "valid", 30.0),
    ("valid_sw_power_estimate", 2, "valid", 20.0),
    ("partial_missing_samples", 4, "partial", 40.0),
    ("failed_collector_dropout", 4, "failed", None),
]


@pytest.mark.parametrize("name,window,outcome,gross", WORKED_TRACES)
def test_reproduces_worked_trace(name, window, outcome, gross, result_validator):
    doc = json.loads((EXAMPLES / f"{name}.samples.json").read_text())
    result = analyze(doc, run_id="run-x", attempt_id="attempt-1", window_s=window)

    assert result["measurement_outcome"] == outcome
    assert result["gross_energy_j"] == gross

    expected = json.loads((EXAMPLES / f"{name}.result.json").read_text())
    assert result["coverage"] == expected["coverage"]

    errors = list(result_validator.iter_errors(result))
    assert not errors, [e.message for e in errors]


def _power_doc(samples, clock_alignable=True):
    return {
        "schema_version": "0.1.0",
        "stream": {
            "measurement_class": "software_estimated", "observable": "power", "boundary": "process_estimate",
            "clock": {"source": "host_utc", "alignable": clock_alignable}, "t0_utc": "2026-12-01T00:00:00Z",
            "channels": [{"id": "ch_p", "quantity": "power", "unit": "W"}],
        },
        "samples": [{"t": t, "channel": "ch_p", "quantity": "power", "value": v, "unit": "W", "quality": q}
                    for t, v, q in samples],
    }


def test_constant_power_is_valid_with_known_energy(result_validator):
    doc = _power_doc([(t, 10.0, "ok") for t in range(11)])
    result = analyze(doc, run_id="r", attempt_id="a", window_s=10)
    assert result["measurement_outcome"] == "valid"
    assert result["gross_energy_j"] == 100.0
    assert result["mean_power_w"] == 10.0
    assert not list(result_validator.iter_errors(result))


def test_missing_coverage_is_partial():
    # samples cover 0..5 but the intended window is 10 s
    doc = _power_doc([(t, 8.0, "ok") for t in range(6)])
    result = analyze(doc, run_id="r", attempt_id="a", window_s=10)
    assert result["measurement_outcome"] == "partial"
    assert result["coverage"]["fraction"] == 0.5
    assert result["mean_power_w"] is None


def test_invalid_clock_is_failed(result_validator):
    doc = _power_doc([(0, 10.0, "ok"), (2, 10.0, "ok"), (1, 10.0, "ok")])  # backward step
    result = analyze(doc, run_id="r", attempt_id="a", window_s=2)
    assert result["measurement_outcome"] == "failed"
    assert result["gross_energy_j"] is None
    assert "clock_unaligned" in result["quality_flags"]
    assert not list(result_validator.iter_errors(result))


def test_recomputation_does_not_overwrite_a_prior_version():
    doc = _power_doc([(t, 10.0, "ok") for t in range(11)])
    v1 = analyze(doc, run_id="r", attempt_id="a", window_s=10)
    # A later analysis version is a distinct, independently digested artifact.
    v2 = dict(v1)
    v2 = analyze(doc, run_id="r", attempt_id="a", window_s=10)
    v2["provenance"] = dict(v2["provenance"], analysis_version="9.9.9")
    assert output_digest(v1) != output_digest(v2)
    assert v1["provenance"]["analysis_version"] == ANALYSIS_VERSION


def test_stream_adapter_provenance_is_carried_into_the_result(result_validator):
    doc = _power_doc([(t, 10.0, "ok") for t in range(3)])
    doc["stream"]["source"] = {"adapter": "RaplSource", "adapter_version": "0.1.0",
                               "channel_ref": "reg:channel/package-0"}
    result = analyze(doc, run_id="r", attempt_id="a", window_s=2,
                     canonical_artifact_digest="sha256:" + "0" * 64)
    assert result["provenance"]["adapter"] == "RaplSource"
    assert result["provenance"]["adapter_version"] == "0.1.0"
    assert result["provenance"]["canonical_artifact_digest"] == "sha256:" + "0" * 64
    assert not list(result_validator.iter_errors(result))


def test_a_gap_is_neither_integrated_across_nor_counted_as_coverage(result_validator):
    # 10 W sampled every second over 0..10 s, with nothing between t=4 and t=8.
    doc = _power_doc([(t, 10.0, "ok") for t in [0, 1, 2, 3, 4, 8, 9, 10]])
    result = analyze(doc, run_id="r", attempt_id="a", window_s=10)
    assert result["measurement_outcome"] == "partial"
    assert result["coverage"]["fraction"] == 0.6   # 10 s span minus the 4 s gap
    assert result["gross_energy_j"] == 60.0        # 4 s + 2 s measured, nothing interpolated
    assert not list(result_validator.iter_errors(result))


def test_jitter_below_the_gap_factor_is_not_a_gap():
    doc = _power_doc([(t, 10.0, "ok") for t in [0, 1.0, 2.2, 3.0, 4.1, 5.0]])
    assert analyze(doc, run_id="r", attempt_id="a", window_s=5)["measurement_outcome"] == "valid"


def test_a_clipped_sample_makes_the_result_partial(result_validator):
    doc = _power_doc([(t, 10.0, "clipped" if t == 5 else "ok") for t in range(11)])
    result = analyze(doc, run_id="r", attempt_id="a", window_s=10)
    assert result["measurement_outcome"] == "partial"
    assert "clipped" in result["quality_flags"]
    assert not list(result_validator.iter_errors(result))


def test_a_failed_acquisition_is_a_failed_measurement_with_no_energy(result_validator):
    doc = _power_doc([(t, 10.0, "ok") for t in range(6)])
    acquisition = {"outcome": "failed", "flags": [], "failure": {"kind": "disconnect", "at_s": 5.0}}
    result = analyze(doc, run_id="r", attempt_id="a", window_s=10, acquisition=acquisition)
    assert result["measurement_outcome"] == "failed"
    assert result["gross_energy_j"] is None
    assert result["acquisition"] == {"outcome": "failed", "failure_kind": "disconnect", "flags": []}
    assert not list(result_validator.iter_errors(result))


def test_a_partial_acquisition_caps_an_otherwise_valid_result(result_validator):
    doc = _power_doc([(t, 10.0, "ok") for t in range(11)])
    result = analyze(doc, run_id="r", attempt_id="a", window_s=10,
                     acquisition={"outcome": "partial", "flags": ["clock_anomaly"], "failure": None})
    assert result["measurement_outcome"] == "partial"
    assert result["gross_energy_j"] == 100.0
    assert "clock_unaligned" in result["quality_flags"]
    assert not list(result_validator.iter_errors(result))


def test_a_successful_acquisition_leaves_a_valid_result_valid():
    doc = _power_doc([(t, 10.0, "ok") for t in range(11)])
    result = analyze(doc, run_id="r", attempt_id="a", window_s=10, acquisition={"outcome": "success", "flags": []})
    assert result["measurement_outcome"] == "valid"


def test_a_coordinated_window_is_integrated_exactly_with_interpolated_edges(result_validator):
    doc = _power_doc([(t, 10.0, "ok") for t in range(11)])
    result = analyze(doc, run_id="r", attempt_id="a", window_offsets=(2.5, 7.5))
    assert result["measurement_outcome"] == "valid"
    assert result["gross_energy_j"] == pytest.approx(50.0)
    assert result["coverage"]["fraction"] == pytest.approx(1.0)
    assert result["window"]["duration_s"] == pytest.approx(5.0)
    assert result["window"]["start_utc"] == "2026-12-01T00:00:02.500000Z"
    assert result["window"]["end_utc"] == "2026-12-01T00:00:07.500000Z"
    assert not list(result_validator.iter_errors(result))


def test_a_window_reaching_past_the_data_is_partial():
    doc = _power_doc([(t, 10.0, "ok") for t in range(11)])
    result = analyze(doc, run_id="r", attempt_id="a", window_offsets=(8.0, 12.0))
    assert result["measurement_outcome"] == "partial"
    assert result["coverage"]["fraction"] == pytest.approx(0.5)
    assert result["gross_energy_j"] == pytest.approx(20.0)


def test_a_window_edge_inside_a_gap_is_not_interpolated_across():
    doc = _power_doc([(t, 10.0, "ok") for t in [0, 1, 2, 3, 7, 8, 9, 10]])
    result = analyze(doc, run_id="r", attempt_id="a", window_offsets=(5.0, 10.0))
    assert result["measurement_outcome"] == "partial"
    assert result["coverage"]["fraction"] == pytest.approx(0.6)   # only 7..10 is measured
    assert result["gross_energy_j"] == pytest.approx(30.0)


def test_raw_current_voltage_windows_interpolate_both_channels():
    samples = []
    for t in range(5):
        samples.append({"t": t, "channel": "ch_i", "quantity": "current", "value": 1.0, "unit": "A", "quality": "ok"})
        samples.append({"t": t, "channel": "ch_v", "quantity": "voltage", "value": 5.0, "unit": "V", "quality": "ok"})
    doc = {"schema_version": "0.1.0",
           "stream": {"measurement_class": "hardware_measured", "observable": "raw_current_voltage", "boundary": "dc_rail",
                      "clock": {"source": "host_utc", "alignable": True}, "t0_utc": "2026-12-01T00:00:00Z",
                      "channels": [{"id": "ch_i", "quantity": "current", "unit": "A"},
                                   {"id": "ch_v", "quantity": "voltage", "unit": "V"}]},
           "samples": samples}
    result = analyze(doc, run_id="r", attempt_id="a", window_offsets=(0.5, 3.5))
    assert result["gross_energy_j"] == pytest.approx(15.0)   # 5 W for 3 s
    assert result["measurement_outcome"] == "valid"
