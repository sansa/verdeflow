#!/usr/bin/env python3
"""Regenerates the INA260 conformance fixtures (deterministic; no hardware).

Each fixture is a native INA260 recording (format verdeflow.ina260.readings,
schemas/v0.1/native/ina260_recording-1.0.0.schema.json) plus an `expect` block
the conformance suite checks. A Pi 5 class 5.1 V rail at 0.8 A, 5 Hz for 2 s
(11 expected readings): current 640 counts, bus voltage 4080 counts, power 408.

Run from apps/collector: python3 conformance/ina260/make_fixtures.py
"""
import copy
import json
import pathlib

HERE = pathlib.Path(__file__).parent
RATE, DURATION = 5.0, 2.0
OK = {"current_raw": 640, "bus_voltage_raw": 4080, "power_raw": 408, "mask_enable": 0x0008, "latency_s": 0.0004}


def reading(t, **overrides):
    return {"t": round(t, 6), **OK, **overrides}


def base(readings, **device):
    return {
        "format": "verdeflow.ina260.readings", "format_version": "1.0.0",
        "adapter": "ina260", "adapter_version": "1.0.0",
        "device": {"model": "INA260", "i2c_bus": 1, "address": 0x40, "manufacturer_id": 0x5449, "die_id": 0x2270,
                   "config_register": 0x6127, "instrument_ref": "reg:instrument/ina260-pi5",
                   "channel_ref": "reg:channel/pi5-dc-main", "driver": "recorded-fixture", **device},
        "lsb": {"current_a": 0.00125, "bus_voltage_v": 0.00125, "power_w": 0.01},
        "units": {"current": "A", "bus_voltage": "V", "power": "W"},
        "settings": {"sample_rate_hz": RATE, "duration_s": DURATION, "averaging": 1, "bus_conversion_time_us": 1100,
                     "current_conversion_time_us": 1100, "max_consecutive_timeouts": 3},
        "clock": {"source": "host_utc", "t0_utc": "2026-12-01T10:00:00Z", "basis": "host_monotonic"},
        "calibration": {"status": "uncalibrated", "reference": None, "performed_at": None, "accuracy_class": None, "notes": None},
        "readings": readings, "failure": None,
    }


steady = [reading(i * 0.2) for i in range(11)]

FIXTURES = {
    "valid_steady": (base(steady), {
        "outcome": "success", "flags": [], "collected_samples": 11, "energy_j": 8.16,
        "description": "Clean 2 s capture: 5.1 V x 0.8 A = 4.08 W for 2 s = 8.16 J."}),
    "transient_timeout": (base([r if i != 5 else {"t": 1.0, "error": "timeout"} for i, r in enumerate(steady)]), {
        "outcome": "partial", "flags": ["missing_samples", "transient_timeout"], "collected_samples": 10,
        "description": "One I2C read times out; acquisition recovers; the reading is a gap."}),
    "persistent_timeout": (base(steady[:5] + [{"t": round(1.0 + 0.2 * i, 6), "error": "timeout"} for i in range(3)]), {
        "outcome": "failed", "failure_kind": "timeout", "collected_samples": 5,
        "flags": ["transient_timeout"],
        "description": "Three consecutive timeouts (the configured maximum) end acquisition: failed."}),
    "disconnect": (base(steady[:6] + [{"t": 1.2, "error": "disconnect"}]), {
        "outcome": "failed", "failure_kind": "disconnect", "collected_samples": 6, "flags": [],
        "description": "The device stops responding mid-run (remote I/O error): failed, partial native data kept."}),
    "missing_samples": (base(steady[:4] + steady[7:]), {
        "outcome": "partial", "flags": ["missing_samples"], "collected_samples": 8,
        "description": "Readings stop for 0.8 s (host overrun): a coverage gap, never fabricated rows."}),
    "overflow": (base([r if i != 5 else reading(1.0, mask_enable=0x000C) for i, r in enumerate(steady)]), {
        "outcome": "partial", "flags": ["clipped"], "collected_samples": 11,
        "description": "The device reports a math overflow on one reading: that sample is clipped."}),
    "read_latency": (base([r if i != 3 else reading(0.6, latency_s=0.15) for i, r in enumerate(steady)]), {
        "outcome": "partial", "flags": ["read_latency"], "collected_samples": 11,
        "description": "One read takes 150 ms (over half the 200 ms period): its timing is suspect."}),
    "reverse_current": (base([reading(i * 0.2, current_raw=0xFD80, power_raw=408) for i in range(11)]), {
        "outcome": "success", "flags": [], "collected_samples": 11, "energy_j": -8.16,
        "description": "Current flows backwards (two's complement -640 counts = -0.8 A); energy is negative, not clipped."}),
    "device_mismatch": (base(steady, manufacturer_id=0x1234, die_id=0x0000), {
        "outcome": "failed", "failure_kind": "device_mismatch", "collected_samples": 0, "flags": [],
        "description": "The device at the commissioned address is not an INA260: acquisition never starts."}),
}

INVALID_UNITS = copy.deepcopy(base(steady))
INVALID_UNITS["lsb"]["current_a"] = 0.001
INVALID_UNITS["expect"] = {"normalize_error": "invalid_units",
                           "description": "A recording claiming a 1 mA current LSB is not an INA260 recording: rejected."}


def main():
    for name, (recording, expect) in FIXTURES.items():
        recording["expect"] = expect
        (HERE / f"{name}.json").write_text(json.dumps(recording, indent=2) + "\n")
    (HERE / "invalid_units.json").write_text(json.dumps(INVALID_UNITS, indent=2) + "\n")
    print(f"wrote {len(FIXTURES) + 1} fixtures to {HERE}")


if __name__ == "__main__":
    main()
