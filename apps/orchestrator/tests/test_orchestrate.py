import json
import pathlib

import pytest
from jsonschema import Draft202012Validator
from referencing import Registry, Resource

from verdeflow_orchestrator import PHASES, orchestrate

REPO = pathlib.Path(__file__).resolve().parents[3]
SCHEMAS = REPO / "schemas" / "v0.1"

MANIFEST = {
    "plan_id": "plan-abc",
    "revision": 1,
    "method": {"warmup_s": 1, "measurement_window_s": 10, "cooldown_s": 1},
    "workload": {"kind": "http_load", "schema_version": "1.0.0",
                 "config": {"target_url": "http://target", "concurrency": 8, "rps": 50}},
    "measurement": {"instruments": [{"kind": "rapl", "schema_version": "1.0.0",
                                     "resource_id": "reg:channel/sim", "config": {"domain": "package", "interval_ms": 100}}]},
}

AT = "2026-12-01T00:00:00Z"


@pytest.fixture(scope="module")
def run_record_validator():
    names = ["capability_descriptor.schema.json", "result.schema.json",
             "environment.schema.json", "run_record.schema.json"]
    schemas = {n: json.loads((SCHEMAS / n).read_text()) for n in names}
    registry = Registry().with_resources([(s["$id"], Resource.from_contents(s)) for s in schemas.values()])
    return Draft202012Validator(schemas["run_record.schema.json"], registry=registry)


def test_clean_run_executes_all_phases_and_emits_a_valid_run_record(run_record_validator):
    bundle = orchestrate(MANIFEST, captured_at_utc=AT)
    assert tuple(bundle["phases"]) == PHASES

    record = bundle["run_record"]
    assert not list(run_record_validator.iter_errors(record)), \
        [e.message for e in run_record_validator.iter_errors(record)]

    assert record["attempt"]["state"] == "succeeded"
    result = record["measurement_results"][0]
    assert result["measurement_outcome"] == "valid"
    assert result["gross_energy_j"] == 100.0          # 10 W x 10 s
    assert result["measurement_class"] == "simulated"  # never physical
    assert "simulated_run" in record["quality_flags"]
    assert record["workload_outcome"]["status"] == "completed"


def test_isolation_record_denies_controller_and_meter(run_record_validator):
    bundle = orchestrate(MANIFEST, captured_at_utc=AT)
    network = bundle["isolation"]["network"]
    assert "controller" not in network and "meter" not in network


def test_participant_failure_yields_no_success_but_retains_evidence(run_record_validator):
    bundle = orchestrate(MANIFEST, fault="disconnect", captured_at_utc=AT)
    record = bundle["run_record"]

    assert record["attempt"]["state"] == "failed"
    assert record["measurement_results"][0]["measurement_outcome"] in ("partial", "failed")
    assert bundle["raw"], "raw evidence must be retained on failure"
    assert not list(run_record_validator.iter_errors(record))  # still a valid, honest record


def test_repeated_runs_have_distinct_repetition_and_attempt_identities():
    rep0 = orchestrate(MANIFEST, repetition_index=0, attempt_sequence=1, captured_at_utc=AT)["run_record"]
    rep1 = orchestrate(MANIFEST, repetition_index=1, attempt_sequence=1, captured_at_utc=AT)["run_record"]
    retry = orchestrate(MANIFEST, repetition_index=0, attempt_sequence=2, captured_at_utc=AT)["run_record"]

    assert rep0["run"]["public_id"] != rep1["run"]["public_id"]          # distinct repetitions
    assert rep0["run"]["public_id"] == retry["run"]["public_id"]          # a retry is the same run
    assert rep0["attempt"]["public_id"] != retry["attempt"]["public_id"]  # distinct attempts
    assert retry["attempt"]["sequence"] == 2


def test_workload_touching_controller_fails_the_run(run_record_validator):
    bundle = orchestrate(MANIFEST, workload_touch="controller", captured_at_utc=AT)
    record = bundle["run_record"]
    assert record["workload_outcome"]["status"] == "failed"
    assert record["attempt"]["state"] == "failed"
    assert not list(run_record_validator.iter_errors(record))
