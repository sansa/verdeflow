from verdeflow_analysis import energy


def power_doc(samples, observable="power"):
    return {
        "schema_version": "0.1.0",
        "stream": {
            "measurement_class": "hardware_measured", "observable": observable, "boundary": "ac_wall",
            "clock": {"source": "ntp_disciplined", "alignable": True}, "t0_utc": "2026-12-01T00:00:00Z",
            "channels": [{"id": "ch_p", "quantity": "power", "unit": "W"}],
        },
        "samples": [{"t": t, "channel": "ch_p", "quantity": "power", "value": v, "unit": "W", "quality": "ok"} for t, v in samples],
    }


def test_trapezoid_constant_power_known_energy():
    # 10 W held for 10 s = 100 J
    doc = power_doc([(t, 10.0) for t in range(11)])
    assert energy.gross_energy_joules(doc) == 100.0


def test_trapezoid_handles_irregular_spacing():
    # (0,0)->(1,10)->(3,10): 0.5*1*10 + 10*2 = 25 J, using actual intervals
    doc = power_doc([(0, 0.0), (1, 10.0), (3, 10.0)])
    assert energy.gross_energy_joules(doc) == 25.0


def test_raw_current_voltage_multiplies_before_integrating():
    doc = {
        "schema_version": "0.1.0",
        "stream": {
            "measurement_class": "hardware_measured", "observable": "raw_current_voltage", "boundary": "dc_rail",
            "clock": {"source": "device_monotonic", "alignable": True}, "t0_utc": "2026-12-01T00:00:00Z",
            "channels": [{"id": "ch_i", "quantity": "current", "unit": "A"}, {"id": "ch_v", "quantity": "voltage", "unit": "V"}],
        },
        "samples": [
            {"t": 0, "channel": "ch_v", "quantity": "voltage", "value": 5.0, "unit": "V", "quality": "ok"},
            {"t": 0, "channel": "ch_i", "quantity": "current", "value": 2.0, "unit": "A", "quality": "ok"},
            {"t": 2, "channel": "ch_v", "quantity": "voltage", "value": 5.0, "unit": "V", "quality": "ok"},
            {"t": 2, "channel": "ch_i", "quantity": "current", "value": 2.0, "unit": "A", "quality": "ok"},
        ],
    }
    # 10 W for 2 s = 20 J
    assert energy.gross_energy_joules(doc) == 20.0


def test_energy_counter_uses_deltas_with_reset():
    doc = {
        "schema_version": "0.1.0",
        "stream": {
            "measurement_class": "hardware_measured", "observable": "energy_counter", "boundary": "ac_wall",
            "clock": {"source": "ntp_disciplined", "alignable": True}, "t0_utc": "2026-12-01T00:00:00Z",
            "counter": {"reset_tolerance": 0},
            "channels": [{"id": "ch_e", "quantity": "energy", "unit": "J"}],
        },
        "samples": [
            {"t": 0, "channel": "ch_e", "quantity": "energy", "value": 100.0, "unit": "J", "quality": "ok"},
            {"t": 1, "channel": "ch_e", "quantity": "energy", "value": 110.0, "unit": "J", "quality": "ok"},
            {"t": 2, "channel": "ch_e", "quantity": "energy", "value": 5.0, "unit": "J", "quality": "ok"},   # reset
            {"t": 3, "channel": "ch_e", "quantity": "energy", "value": 9.0, "unit": "J", "quality": "ok"},
        ],
    }
    # 10 (100->110) + dropped reset segment + 4 (5->9) = 14 J
    assert energy.counter_energy_joules(energy.series(doc, "energy"), None) == 14.0


def test_backward_timestamp_is_not_monotonic():
    doc = power_doc([(0, 10.0), (2, 10.0), (1, 10.0)])
    assert energy.timestamps_monotonic(doc) is False
