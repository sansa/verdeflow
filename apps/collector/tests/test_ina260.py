import pytest

from verdeflow_collector.adapters import (
    ConfigInvalid, INA260Adapter, INA260Config, INA260Target, LifecycleError, RecordedTransport,
)
from verdeflow_collector.adapters.ina260 import (
    DEFAULT_CONFIG, MANUFACTURER_ID, capability, decode_bus_voltage_v, decode_current_a, decode_power_w,
)


def test_decoding_uses_the_fixed_lsbs_and_twos_complement_current():
    assert decode_current_a(640) == pytest.approx(0.8)
    assert decode_current_a(0xFD80) == pytest.approx(-0.8)   # -640 counts
    assert decode_current_a(0x7FFF) == pytest.approx(40.95875)
    assert decode_bus_voltage_v(4080) == pytest.approx(5.1)
    assert decode_bus_voltage_v(28800) == pytest.approx(36.0)
    assert decode_power_w(408) == pytest.approx(4.08)


def test_default_settings_produce_the_power_on_config_register():
    assert INA260Config(sample_rate_hz=5, duration_s=1).config_register() == DEFAULT_CONFIG == 0x6127
    word = INA260Config(sample_rate_hz=1, duration_s=1, averaging=16, bus_conversion_time_us=588,
                        current_conversion_time_us=8244).config_register()
    assert word == 0x6000 | (2 << 9) | (3 << 6) | (7 << 3) | 0b111


@pytest.mark.parametrize("kwargs, message", [
    (dict(sample_rate_hz=0), "positive"),
    (dict(sample_rate_hz=2000), "not supported"),
    (dict(averaging=3), "averaging"),
    (dict(bus_conversion_time_us=1000), "bus_conversion_time_us"),
    (dict(sample_rate_hz=500, averaging=1), "faster than the device"),           # 2.2 ms conversion period
    (dict(sample_rate_hz=10, averaging=1024, bus_conversion_time_us=1100), "faster than the device"),
    (dict(max_consecutive_timeouts=0), "at least 1"),
])
def test_unsupported_settings_are_refused(kwargs, message):
    config = INA260Config(**{"sample_rate_hz": 5, "duration_s": 2, **kwargs})
    with pytest.raises(ConfigInvalid, match=message):
        config.validate()


def test_an_address_outside_the_ina260_range_is_refused():
    adapter = INA260Adapter(RecordedTransport({"device": {"manufacturer_id": MANUFACTURER_ID, "die_id": 0x2270}}),
                            INA260Target(address=0x50))
    with pytest.raises(ConfigInvalid, match="outside"):
        adapter.validate(INA260Config(sample_rate_hz=5, duration_s=2))


def test_lifecycle_operations_out_of_order_are_refused():
    adapter = INA260Adapter(RecordedTransport({"device": {"manufacturer_id": MANUFACTURER_ID, "die_id": 0x2270}}))
    with pytest.raises(LifecycleError):
        adapter.start()
    with pytest.raises(LifecycleError):
        adapter.collect()


def test_prepare_writes_the_configuration_and_records_identity():
    transport = RecordedTransport({"device": {"manufacturer_id": MANUFACTURER_ID, "die_id": 0x2270}})
    adapter = INA260Adapter(transport, INA260Target(address=0x41, instrument_ref="reg:instrument/x", channel_ref="reg:channel/y"))
    adapter.prepare(INA260Config(sample_rate_hz=5, duration_s=2, averaging=4))
    assert transport.configured == 0x6000 | (1 << 9) | (4 << 6) | (4 << 3) | 0b111
    identity = adapter.identity().to_dict()
    assert identity["device_id"] == "i2c-1:0x41"
    assert identity["firmware"] == "die 0x2270"
    assert identity["channel_ref"] == "reg:channel/y"


def test_capability_is_hardware_raw_current_voltage_at_the_dc_rail_without_an_accuracy_claim():
    cap = capability(5.0)
    assert (cap["measurement_class"], cap["observable"], cap["boundary"]) == ("hardware_measured", "raw_current_voltage", "dc_rail")
    assert cap["accuracy_class"] is None   # unknown until calibrated, never zero uncertainty
    assert [c["unit"] for c in cap["channels"]] == ["A", "V"]
