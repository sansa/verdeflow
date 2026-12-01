import errno
import io
import json

import pytest

from verdeflow_analysis import analyze
from verdeflow_collector import measure
from verdeflow_collector.adapters import (
    ConfigInvalid, DeviceMismatch, INA260Adapter, INA260Config, INA260Target, TransportDisconnected, TransportTimeout,
    run_acquisition,
)
from verdeflow_collector.adapters.conformance import check_bundle
from verdeflow_collector.adapters.ina260 import conversion_period_from_register, normalize
from verdeflow_collector.adapters.smbus_transport import SMBusTransport, swap16


class FakeClock:
    """Monotonic seconds that advance only when slept on or when the bus is used."""
    def __init__(self):
        self.now = 1000.0
        self.slept = []

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.slept.append(seconds)
        self.now += max(seconds, 0)


class FakeINA260Bus:
    """An INA260 behind the SMBus word API (little-endian on the wire)."""
    TRANSFER_S = 0.0002  # each word transfer takes 200 us

    def __init__(self, clock, *, address=0x40, registers=None, ignore_writes=False, errors=None):
        self.clock = clock
        self.address = address
        self.registers = {0x00: 0x6127, 0x01: 640, 0x02: 4080, 0x03: 408, 0x06: 0x0008, 0xFE: 0x5449, 0xFF: 0x2270}
        self.registers.update(registers or {})
        self.ignore_writes = ignore_writes
        self.errors = errors or {}   # {read_number: errno} raised on that read (1-based)
        self.reads = 0
        self.closed = False
        self.addresses_used = set()

    def read_word_data(self, address, register):
        self.addresses_used.add(address)
        self.reads += 1
        self.clock.now += self.TRANSFER_S
        if self.reads in self.errors:
            code = self.errors[self.reads]
            raise TimeoutError(code, "Connection timed out") if code == errno.ETIMEDOUT else OSError(code, "Remote I/O error")
        if address != self.address:
            raise OSError(errno.EREMOTEIO, "Remote I/O error")
        return swap16(self.registers[register])

    def write_word_data(self, address, register, value):
        self.addresses_used.add(address)
        self.clock.now += self.TRANSFER_S
        if not self.ignore_writes:
            self.registers[register] = swap16(value)

    def close(self):
        self.closed = True


def make_transport(bus, clock):
    return SMBusTransport(1, 0x40, bus_factory=lambda n: bus, clock=clock, sleep=clock.sleep,
                          utc_now=lambda: "2026-12-01T10:00:00Z")


def test_words_are_byte_swapped_between_smbus_and_the_ina260():
    clock = FakeClock()
    transport = make_transport(FakeINA260Bus(clock), clock)
    assert transport.read_identity() == {"manufacturer_id": 0x5449, "die_id": 0x2270, "config": 0x6127}


def test_configure_writes_and_verifies_the_register():
    clock = FakeClock()
    bus = FakeINA260Bus(clock)
    transport = make_transport(bus, clock)
    word = INA260Config(sample_rate_hz=5, duration_s=1, averaging=4).config_register()
    transport.configure(word)
    assert bus.registers[0x00] == word
    assert transport._settle_s == pytest.approx(conversion_period_from_register(word))


def test_a_configuration_that_does_not_take_effect_is_a_device_mismatch():
    clock = FakeClock()
    transport = make_transport(FakeINA260Bus(clock, ignore_writes=True), clock)
    with pytest.raises(DeviceMismatch, match="did not take effect"):
        transport.configure(0x6327)


@pytest.mark.parametrize("code, error", [
    (errno.ETIMEDOUT, TransportTimeout), (errno.EAGAIN, TransportTimeout), (errno.EBUSY, TransportTimeout),
    (errno.EREMOTEIO, TransportDisconnected), (errno.ENXIO, TransportDisconnected), (errno.EIO, TransportDisconnected),
])
def test_kernel_errors_map_onto_the_contract(code, error):
    clock = FakeClock()
    transport = make_transport(FakeINA260Bus(clock, errors={1: code}), clock)
    with pytest.raises(error):
        transport.read_identity()


def test_a_missing_bus_or_missing_permission_is_reported_clearly():
    def missing(n):
        raise FileNotFoundError(errno.ENOENT, "No such file")

    def denied(n):
        raise PermissionError(errno.EACCES, "Permission denied")

    with pytest.raises(TransportDisconnected, match="I2C enabled"):
        SMBusTransport(1, 0x40, bus_factory=missing).read_identity()
    with pytest.raises(ConfigInvalid, match="i2c group"):
        SMBusTransport(1, 0x40, bus_factory=denied).read_identity()


def test_reads_are_paced_to_the_schedule_and_timed():
    clock = FakeClock()
    transport = make_transport(FakeINA260Bus(clock), clock)
    transport.configure(0x6127)
    transport.begin()
    assert clock.slept[0] == pytest.approx(0.0022)   # one conversion period to settle
    first = transport.read_sample(0.0)
    second = transport.read_sample(0.2)
    assert first["t"] == pytest.approx(0.0)
    assert second["t"] == pytest.approx(0.2)          # slept until due
    assert second["latency_s"] == pytest.approx(4 * FakeINA260Bus.TRANSFER_S)
    assert (second["current"], second["bus_voltage"]) == (640, 4080)


def test_a_live_acquisition_conforms_and_measures():
    clock = FakeClock()
    bus = FakeINA260Bus(clock)
    target = INA260Target(i2c_bus=1, address=0x40, channel_ref="reg:channel/pi5-dc-main")
    bundle = run_acquisition(INA260Adapter(make_transport(bus, clock), target), INA260Config(sample_rate_hz=5, duration_s=2))

    assert check_bundle(bundle) == []
    assert normalize(bundle["native"])["canonical"] == bundle["canonical_samples"]
    assert bundle["acquisition"]["outcome"] == "success"
    assert bundle["identity"]["driver"] == "injected-bus"
    assert bus.addresses_used == {0x40}, "only the commissioned address is touched"
    assert bus.closed
    result = analyze(bundle["canonical_samples"], run_id="r", attempt_id="a", window_s=2, acquisition=bundle["acquisition"])
    assert result["measurement_outcome"] == "valid"
    assert result["gross_energy_j"] == pytest.approx(8.16)


def test_unplugging_mid_run_fails_explicitly_and_a_reattached_device_measures_again():
    clock = FakeClock()
    # identity (3 reads) + config readback (1) + 6 samples x 4 reads, then the device stops answering
    bus = FakeINA260Bus(clock, errors={n: errno.EREMOTEIO for n in range(4 + 6 * 4 + 1, 200)})
    failed = run_acquisition(INA260Adapter(make_transport(bus, clock)), INA260Config(sample_rate_hz=5, duration_s=2))
    assert failed["acquisition"]["outcome"] == "failed"
    assert failed["acquisition"]["failure"]["kind"] == "disconnect"
    assert "Remote I/O error" in failed["acquisition"]["failure"]["message"]
    assert failed["native"]["readings"][-1]["error"] == "disconnect"
    assert check_bundle(failed) == []

    reattached = FakeINA260Bus(clock)
    again = run_acquisition(INA260Adapter(make_transport(reattached, clock)), INA260Config(sample_rate_hz=5, duration_s=2))
    assert again["acquisition"]["outcome"] == "success", "a new acquisition after reattach measures cleanly"


def run_measure(monkeypatch, capsys, spec, bus_factory=None):
    clock = FakeClock()
    if bus_factory is not None:
        monkeypatch.setattr(measure, "INA260_TRANSPORT", lambda bus_no, address: SMBusTransport(
            bus_no, address, bus_factory=lambda n: bus_factory(clock), clock=clock, sleep=clock.sleep,
            utc_now=lambda: "2026-12-01T10:00:00Z"))
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps(spec)))
    code = measure.main()
    return code, capsys.readouterr()


def ina260_spec(**config):
    return {"source": "ina260", "window_s": 2, "sample_rate_hz": 5, "run_id": "r", "attempt_id": "a",
            "channel_ref": "reg:channel/pi5-dc-main",
            "config": {"sample_rate_hz": 5, "instrument_ref": "reg:instrument/ina260-pi5",
                       "device": {"i2c_bus": 1, "address": 64}, "calibration": {"status": "uncalibrated"}, **config}}


def test_the_measure_command_runs_an_ina260_acquisition(monkeypatch, capsys):
    code, out = run_measure(monkeypatch, capsys, ina260_spec(), bus_factory=lambda clock: FakeINA260Bus(clock))
    assert code == 0, out.err
    doc = json.loads(out.out)
    assert doc["result"]["measurement_class"] == "hardware_measured"
    assert doc["result"]["measurement_outcome"] == "valid"
    assert doc["result"]["gross_energy_j"] == pytest.approx(8.16)
    assert doc["canonical_samples"]["stream"]["source"]["channel_ref"] == "reg:channel/pi5-dc-main"
    assert doc["raw"]["format"] == "verdeflow.ina260.readings", "the native recording is returned for sealing"
    assert doc["acquisition"]["outcome"] == "success"


def test_the_measure_command_refuses_without_a_commissioned_connection(monkeypatch, capsys):
    code, out = run_measure(monkeypatch, capsys, ina260_spec(device={}))
    assert code == 1
    assert "no connection" in out.err


def test_the_measure_command_reports_a_wrong_device(monkeypatch, capsys):
    code, out = run_measure(monkeypatch, capsys, ina260_spec(),
                            bus_factory=lambda clock: FakeINA260Bus(clock, registers={0xFE: 0x1234}))
    assert code == 1
    assert "device_mismatch" in out.err
