import pytest

from verdeflow_collector.adapters import INA260Adapter, INA260Config, run_acquisition
from verdeflow_collector.adapters.qualification import compare, record, summarize
from verdeflow_collector.adapters.smbus_transport import SMBusTransport

from test_ina260_transport import FakeClock, FakeINA260Bus


def capture(**bus_kwargs):
    clock = FakeClock()
    bus = FakeINA260Bus(clock, **bus_kwargs)
    transport = SMBusTransport(1, 0x40, bus_factory=lambda n: bus, clock=clock, sleep=clock.sleep,
                               utc_now=lambda: "2026-12-01T10:00:00Z")
    return run_acquisition(INA260Adapter(transport), INA260Config(sample_rate_hz=10, duration_s=2))


def test_summary_reports_means_rate_timing_and_the_verdict():
    summary = summarize(capture())
    assert summary["readings"] == 21
    assert summary["voltage_v"]["mean"] == pytest.approx(5.1)
    assert summary["current_a"]["mean"] == pytest.approx(0.8)
    assert summary["power_w"]["mean"] == pytest.approx(4.08)
    assert summary["achieved_rate_hz"] == pytest.approx(10.0)
    assert summary["interval_s"]["median"] == pytest.approx(0.1)
    assert summary["latency_s"]["max"] == pytest.approx(0.0008)
    assert summary["acquisition"]["outcome"] == "success"


def test_comparison_against_a_reference_passes_within_tolerance_and_fails_outside():
    summary = summarize(capture())
    ok = compare(summary, {"voltage_v": 5.08, "current_a": 0.81}, tolerance_pct=2.0)
    assert ok["pass"]
    assert ok["checks"]["voltage_v"]["error_pct"] == pytest.approx((5.1 - 5.08) / 5.08 * 100)
    bad = compare(summary, {"current_a": 0.70}, tolerance_pct=2.0)
    assert not bad["pass"]
    assert bad["checks"]["current_a"]["pass"] is False
    assert compare(summary, {}, 2.0)["pass"] is False, "no reference, no pass"


def test_a_failed_capture_never_qualifies():
    import errno
    summary = summarize(capture(errors={n: errno.EREMOTEIO for n in range(10, 200)}))
    assert summary["acquisition"]["outcome"] == "failed"
    assert compare(summary, {"voltage_v": 5.1}, 2.0)["pass"] is False


def test_the_record_keeps_the_native_evidence():
    bundle = capture()
    rec = record(bundle, summarize(bundle), step="reference_check", operator="lab", reference={"voltage_v": 5.1})
    assert rec["format"] == "verdeflow.ina260.qualification"
    assert rec["native"]["format"] == "verdeflow.ina260.readings"
    assert rec["canonical_digest"] == bundle["canonical_digest"]
