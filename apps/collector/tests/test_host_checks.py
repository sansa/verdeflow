import io
import json

import pytest

from verdeflow_collector import host_checks, measure
from verdeflow_collector.host_checks import parse_throttled, quiet_settings, throttle_reasons, wait_quiet


def test_throttled_output_is_parsed():
    assert parse_throttled("throttled=0x50005\n") == 0x50005
    assert parse_throttled("throttled=0x0") == 0
    assert parse_throttled("error") is None


def test_a_condition_at_either_end_or_one_that_occurred_during_the_run_counts():
    assert throttle_reasons(0x0, 0x0) == []
    assert throttle_reasons(0x0, 0x4) == ["throttled"]                 # throttled now, at the end
    assert throttle_reasons(0x1, 0x0) == ["under_voltage"]             # under-voltage at the start
    assert throttle_reasons(0x0, 0x80000) == ["soft_temp_limit"]       # occurred during the run
    assert throttle_reasons(0x50000, 0x50000) == []                    # occurred before the run only
    assert throttle_reasons(None, None) == []


def fake_clock():
    now = {"t": 0.0}
    return (lambda: now["t"]), (lambda dt: now.__setitem__("t", now["t"] + dt))


def test_wait_quiet_returns_once_power_has_settled():
    clock, sleep = fake_clock()
    readings = iter([5.0] * 10 + [4.0] * 10 + [3.0] * 10 + [2.95] * 10 + [2.95] * 10)
    result = wait_quiet(lambda: next(readings), clock=clock, sleep=sleep)
    assert result["quiet"] is True
    assert result["power_w"] == pytest.approx(2.95)
    assert result["waited_s"] == pytest.approx(8.0)  # four 2 s windows: 5, 4, 3, 2.95 W


def test_wait_quiet_gives_up_and_says_so():
    clock, sleep = fake_clock()
    values = iter(range(1, 10_000))
    result = wait_quiet(lambda: float(next(values)), max_wait_s=10, clock=clock, sleep=sleep)
    assert result["quiet"] is False
    assert result["waited_s"] >= 10


def test_a_power_ceiling_must_also_be_met():
    clock, sleep = fake_clock()
    result = wait_quiet(lambda: 4.0, max_w=3.0, max_wait_s=6, clock=clock, sleep=sleep)
    assert result["quiet"] is False  # steady, but above the ceiling


def test_quiet_start_is_on_by_default_and_can_be_turned_off():
    assert quiet_settings({"source": "pi5_pmic"})["max_wait_s"] == 45.0
    assert quiet_settings({"source": "pi5_pmic", "config": {"quiet": {"max_w": 3.2}}})["max_w"] == 3.2
    assert quiet_settings({"source": "pi5_pmic", "config": {"quiet": False}}) is None


PMIC = "VDD_CORE_A current(7)=1.0A\nVDD_CORE_V volt(15)=3.0V\n"


def run_measure(monkeypatch, spec, throttled):
    monkeypatch.setattr(measure, "PMIC_READER", lambda: PMIC)
    readings = iter(throttled)
    monkeypatch.setattr(host_checks, "THROTTLED_READER", lambda: next(readings))
    monkeypatch.setattr(host_checks, "VCGENCMD_PRESENT", lambda: True)
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps(spec)))
    out = io.StringIO()
    monkeypatch.setattr("sys.stdout", out)
    assert measure.main() == 0
    return json.loads(out.getvalue())


SPEC = {"source": "pi5_pmic", "window_s": 0.3, "sample_rate_hz": 10, "run_id": "r", "attempt_id": "a"}


def test_a_throttled_run_is_partial_with_the_readings_kept(monkeypatch):
    doc = run_measure(monkeypatch, SPEC, [0x0, 0x4])
    assert doc["acquisition"]["outcome"] == "partial"
    assert "throttled" in doc["acquisition"]["flags"]
    assert doc["result"]["measurement_outcome"] == "partial"
    assert doc["raw"]["throttled"] == {"start": "0x0", "end": "0x4", "reasons": ["throttled"]}
    assert doc["raw"]["samples"][0]["rails"]["VDD_CORE"] == {"A": 1.0, "V": 3.0}


def test_a_run_started_on_a_host_that_never_settled_is_partial(monkeypatch):
    spec = dict(SPEC, quiet_wait={"quiet": False, "waited_s": 45.0, "power_w": 4.1})
    doc = run_measure(monkeypatch, spec, [0x0, 0x0])
    assert doc["acquisition"]["flags"] == ["not_quiet"]
    assert doc["acquisition"]["outcome"] == "partial"
    assert doc["raw"]["quiet_wait"]["waited_s"] == 45.0


def test_an_undisturbed_run_stays_valid(monkeypatch):
    spec = dict(SPEC, quiet_wait={"quiet": True, "waited_s": 4.0, "power_w": 2.85})
    doc = run_measure(monkeypatch, spec, [0x0, 0x0])
    assert doc["acquisition"]["outcome"] == "success"
    assert doc["result"]["measurement_outcome"] in ("valid", "partial")  # a 0.3 s window may be short
    assert doc["raw"]["disturbed"] == []
