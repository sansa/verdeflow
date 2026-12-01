"""INA260 adapter: Texas Instruments INA260 current/voltage/power monitor on I2C
(e.g. a breakout wired high-side into a Raspberry Pi's DC supply rail).

hardware_measured / raw_current_voltage / dc_rail. The INA260 has an integrated
shunt and reports current, bus voltage, and power in fixed-LSB registers; it has
no clock of its own, so readings are timestamped by the acquisition host.

This module is hardware-free. It talks to the device only through an injected
Transport (read identity, configure, read one sample). The live I2C transport
(smbus2 on /dev/i2c-N) and on-hardware qualification are issue #34; the
conformance fixtures drive this adapter through a RecordedTransport.

Register values and LSBs are from the TI INA260 datasheet; confirm them at
commissioning (doc/protocol/METER_ADAPTER_CONTRACT.md).
"""
import math
from dataclasses import dataclass, field
from typing import List, Optional, Protocol

from .contract import (
    AdapterError, AdapterIdentity, Calibration, ConfigInvalid, DeviceMismatch, EndOfStream, InvalidUnits,
    MeterAdapter, TransportDisconnected, TransportTimeout, acquisition_status, check_units, digest,
)

ADAPTER = "ina260"
ADAPTER_VERSION = "1.0.0"
NATIVE_FORMAT = "verdeflow.ina260.readings"
NATIVE_FORMAT_VERSION = "1.0.0"
MODEL = "INA260"

# Registers
REG_CONFIG = 0x00
REG_CURRENT = 0x01
REG_BUS_VOLTAGE = 0x02
REG_POWER = 0x03
REG_MASK_ENABLE = 0x06
REG_MANUFACTURER_ID = 0xFE
REG_DIE_ID = 0xFF

MANUFACTURER_ID = 0x5449  # "TI"
DIE_ID = 0x2270

# Fixed LSBs (integrated shunt; no calibration register)
CURRENT_LSB_A = 0.00125      # 1.25 mA, signed two's complement
BUS_VOLTAGE_LSB_V = 0.00125  # 1.25 mV, unsigned (bit 15 is always 0)
POWER_LSB_W = 0.01           # 10 mW, unsigned
LSB = {"current_a": CURRENT_LSB_A, "bus_voltage_v": BUS_VOLTAGE_LSB_V, "power_w": POWER_LSB_W}
NATIVE_UNITS = {"current": "A", "bus_voltage": "V", "power": "W"}

# Mask/Enable flags
MASK_OVF = 1 << 2   # math overflow: the power calculation overflowed
MASK_CVRF = 1 << 3  # conversion ready

# Configuration register fields (code = index)
AVERAGING = (1, 4, 16, 64, 128, 256, 512, 1024)
CONVERSION_TIMES_US = (140, 204, 332, 588, 1100, 2116, 4156, 8244)
CONFIG_FIXED_BITS = 0x6000         # bits 14-12 read as 110
MODE_CONTINUOUS_SHUNT_AND_BUS = 0b111
DEFAULT_CONFIG = 0x6127            # power-on default: AVG 1, 1.1 ms / 1.1 ms, continuous

I2C_ADDRESSES = range(0x40, 0x50)  # set by the A0/A1 pins
MAX_BUS_VOLTAGE_V = 36.0
MAX_SAMPLE_RATE_HZ = 1000.0        # practical I2C polling ceiling for this adapter

GAP_FACTOR = 1.5      # a reading later than 1.5 periods after the previous one leaves a gap
LATENCY_FACTOR = 0.5  # a read taking longer than half a period has uncertain timing


@dataclass
class INA260Config:
    """Acquisition settings from the manifest (plugin instrument.ina260 1.0.0)."""
    sample_rate_hz: float
    duration_s: float
    averaging: int = 1
    bus_conversion_time_us: int = 1100
    current_conversion_time_us: int = 1100
    max_consecutive_timeouts: int = 3

    @property
    def period_s(self) -> float:
        return 1.0 / self.sample_rate_hz

    @property
    def conversion_period_s(self) -> float:
        """How often the device produces a new current+voltage result."""
        return self.averaging * (self.bus_conversion_time_us + self.current_conversion_time_us) / 1e6

    def expected_samples(self) -> int:
        return int(math.floor(self.duration_s * self.sample_rate_hz + 1e-9)) + 1

    def config_register(self) -> int:
        return (CONFIG_FIXED_BITS
                | AVERAGING.index(self.averaging) << 9
                | CONVERSION_TIMES_US.index(self.bus_conversion_time_us) << 6
                | CONVERSION_TIMES_US.index(self.current_conversion_time_us) << 3
                | MODE_CONTINUOUS_SHUNT_AND_BUS)

    def validate(self) -> None:
        if not (self.sample_rate_hz > 0):
            raise ConfigInvalid("sample_rate_hz must be positive")
        if self.sample_rate_hz > MAX_SAMPLE_RATE_HZ:
            raise ConfigInvalid(f"sample_rate_hz above {MAX_SAMPLE_RATE_HZ:g} Hz is not supported")
        if not (self.duration_s > 0):
            raise ConfigInvalid("duration_s must be positive")
        if self.averaging not in AVERAGING:
            raise ConfigInvalid(f"averaging must be one of {AVERAGING}")
        for name in ("bus_conversion_time_us", "current_conversion_time_us"):
            if getattr(self, name) not in CONVERSION_TIMES_US:
                raise ConfigInvalid(f"{name} must be one of {CONVERSION_TIMES_US}")
        if self.max_consecutive_timeouts < 1:
            raise ConfigInvalid("max_consecutive_timeouts must be at least 1")
        if self.period_s < self.conversion_period_s:
            raise ConfigInvalid(
                f"sample_rate_hz {self.sample_rate_hz:g} is faster than the device produces new results "
                f"({1 / self.conversion_period_s:.1f} Hz at averaging {self.averaging} and "
                f"{self.bus_conversion_time_us}+{self.current_conversion_time_us} µs conversions)")


@dataclass
class INA260Target:
    """The commissioned device and channel (from the instrument registry, not the
    manifest): where it is, how it is calibrated, and how its clock is classed."""
    i2c_bus: int = 1
    address: int = 0x40
    instrument_ref: Optional[str] = None
    channel_ref: Optional[str] = None
    clock_source: str = "host_utc"  # host_utc | ntp_disciplined (if the host clock is disciplined)
    calibration: Calibration = field(default_factory=Calibration)

    def device_id(self) -> str:
        return f"i2c-{self.i2c_bus}:0x{self.address:02x}"


class Transport(Protocol):
    """How the adapter reaches the device. A live transport (issue #34) reads the
    I2C registers; RecordedTransport replays a native recording."""
    driver: str

    def read_identity(self) -> dict: ...                 # {manufacturer_id, die_id, config}
    def configure(self, config_word: int) -> None: ...
    def begin(self) -> str: ...                          # starts the acquisition clock; returns t0 (UTC ISO 8601)
    def read_sample(self, due_s: float) -> dict: ...     # {t, current, bus_voltage, power, mask_enable, latency_s}
    def close(self) -> None: ...


def conversion_period_from_register(word: int) -> float:
    """Seconds between new current+voltage results for a configuration register value."""
    averaging = AVERAGING[(word >> 9) & 0b111]
    bus = CONVERSION_TIMES_US[(word >> 6) & 0b111]
    current = CONVERSION_TIMES_US[(word >> 3) & 0b111]
    return averaging * (bus + current) / 1e6


# -- decoding -------------------------------------------------------------------

def decode_current_a(raw: int) -> float:
    raw &= 0xFFFF
    signed = raw - 0x10000 if raw & 0x8000 else raw
    return signed * CURRENT_LSB_A


def decode_bus_voltage_v(raw: int) -> float:
    return (raw & 0x7FFF) * BUS_VOLTAGE_LSB_V


def decode_power_w(raw: int) -> float:
    return (raw & 0xFFFF) * POWER_LSB_W


# -- normalization (pure: native recording -> canonical stream) -----------------

def capability(rate_hz: Optional[float], clock_source: str = "host_utc", calibration: Optional[Calibration] = None) -> dict:
    cap = {
        "measurement_class": "hardware_measured",
        "observable": "raw_current_voltage",
        "boundary": "dc_rail",
        "native_rate_hz": rate_hz,
        "clock": {"source": clock_source, "alignable": True},
        "channels": [
            {"id": "ch_i", "quantity": "current", "unit": "A"},
            {"id": "ch_v", "quantity": "voltage", "unit": "V"},
        ],
        "accuracy_class": (calibration or Calibration()).accuracy_class,
    }
    return cap


def check_native(native: dict) -> None:
    """Reject a recording that is not an INA260 recording in the expected units/LSBs."""
    if native.get("format") != NATIVE_FORMAT:
        raise InvalidUnits(f"not an INA260 recording (format {native.get('format')!r})")
    if native.get("device", {}).get("model") != MODEL:
        raise DeviceMismatch(f"recording is for {native.get('device', {}).get('model')!r}, not {MODEL}")
    if native.get("units") != NATIVE_UNITS:
        raise InvalidUnits(f"recording units {native.get('units')!r} differ from {NATIVE_UNITS}")
    lsb = native.get("lsb") or {}
    for key, expected in LSB.items():
        if not isinstance(lsb.get(key), (int, float)) or not math.isclose(lsb[key], expected, rel_tol=1e-9):
            raise InvalidUnits(f"recording LSB {key}={lsb.get(key)!r} differs from the INA260's {expected}")


def normalize(native: dict) -> dict:
    """Canonical stream + flags from a native INA260 recording. Deterministic, so a
    sealed native file can always be re-normalized and audited. Readings with an
    error are gaps (never fabricated rows); overflow marks a sample `clipped`."""
    check_native(native)
    settings = native["settings"]
    period = 1.0 / settings["sample_rate_hz"]
    channels = capability(settings["sample_rate_hz"], native["clock"]["source"])["channels"]
    check_units(channels)

    samples: List[dict] = []
    flags = set()
    prev_t: Optional[float] = None
    for reading in native["readings"]:
        if "error" in reading:
            if reading["error"] == "timeout":
                flags.add("transient_timeout")
            continue
        t = reading["t"]
        if reading["bus_voltage_raw"] & 0x8000:
            flags.add("malformed_sample")  # bit 15 of the bus-voltage register is always 0
            continue
        quality = "ok"
        if reading.get("mask_enable", 0) & MASK_OVF:
            quality = "clipped"
            flags.add("clipped")
        if reading.get("latency_s", 0.0) > LATENCY_FACTOR * period:
            quality = "suspect"
            flags.add("read_latency")
        if prev_t is not None:
            if t < prev_t:
                flags.add("clock_anomaly")
                quality = "suspect"
            elif t - prev_t > GAP_FACTOR * period + 1e-9:
                flags.add("missing_samples")
        prev_t = t if prev_t is None or t >= prev_t else prev_t
        samples.append({"t": t, "channel": "ch_i", "quantity": "current",
                        "value": round(decode_current_a(reading["current_raw"]), 6), "unit": "A", "quality": quality})
        samples.append({"t": t, "channel": "ch_v", "quantity": "voltage",
                        "value": round(decode_bus_voltage_v(reading["bus_voltage_raw"]), 6), "unit": "V", "quality": quality})


    canonical = {
        "schema_version": "0.1.0",
        "stream": {
            "measurement_class": "hardware_measured",
            "observable": "raw_current_voltage",
            "boundary": "dc_rail",
            "clock": {"source": native["clock"]["source"], "alignable": True},
            "t0_utc": native["clock"]["t0_utc"],
            "source": {k: v for k, v in {
                "instrument_id": native["device"].get("instrument_ref"),
                "channel_ref": native["device"].get("channel_ref"),
                "adapter": native["adapter"],
                "adapter_version": native["adapter_version"],
            }.items() if v},
            "channels": channels,
        },
        "samples": samples,
    }
    return {"canonical": canonical, "flags": sorted(flags), "collected": len(samples) // 2}


# -- adapter --------------------------------------------------------------------

class INA260Adapter(MeterAdapter):
    def __init__(self, transport: Transport, target: Optional[INA260Target] = None):
        super().__init__()
        self.transport = transport
        self.target = target or INA260Target()
        self.config: Optional[INA260Config] = None
        self._device: dict = {}
        self._t0_utc: Optional[str] = None
        self._readings: List[dict] = []
        self._failure: Optional[dict] = None
        self._flags = set()

    def discover(self) -> dict:
        rate = self.config.sample_rate_hz if self.config else None
        return capability(rate, self.target.clock_source, self.target.calibration)

    def identity(self) -> AdapterIdentity:
        die = self._device.get("die_id")
        return AdapterIdentity(
            adapter=ADAPTER, adapter_version=ADAPTER_VERSION, model=MODEL, device_id=self.target.device_id(),
            instrument_ref=self.target.instrument_ref, channel_ref=self.target.channel_ref,
            driver=getattr(self.transport, "driver", None), firmware=f"die 0x{die:04x}" if die is not None else None,
        )

    def validate(self, config: INA260Config) -> None:
        if self.target.address not in I2C_ADDRESSES:
            raise ConfigInvalid(f"I2C address 0x{self.target.address:02x} is outside 0x40-0x4f")
        if self.target.clock_source not in ("host_utc", "ntp_disciplined"):
            raise ConfigInvalid(f"clock_source {self.target.clock_source!r} is not a host clock")
        config.validate()

    def prepare(self, config: INA260Config) -> None:
        self._require("idle", "prepare")
        self.validate(config)
        self.config = config
        self._device = dict(self.transport.read_identity())
        if self._device.get("manufacturer_id") != MANUFACTURER_ID or self._device.get("die_id") != DIE_ID:
            raise DeviceMismatch(
                f"device at {self.target.device_id()} reports manufacturer 0x{self._device.get('manufacturer_id', 0):04x}, "
                f"die 0x{self._device.get('die_id', 0):04x}; expected an INA260 (0x{MANUFACTURER_ID:04x}/0x{DIE_ID:04x})")
        self.transport.configure(config.config_register())
        self._device["config"] = config.config_register()
        self.state = "prepared"

    def start(self) -> None:
        self._require("prepared", "start")
        self._t0_utc = self.transport.begin()
        self.state = "acquiring"

    def collect(self) -> None:
        self._require("acquiring", "collect")
        config = self.config
        period = config.period_s
        k = 0
        consecutive_timeouts = 0
        last_t = None
        while True:
            due = k * period
            if due > config.duration_s + 1e-9 or (last_t is not None and last_t >= config.duration_s - 1e-9):
                break
            try:
                reading = self.transport.read_sample(due)
            except EndOfStream:
                break
            except TransportTimeout as error:
                consecutive_timeouts += 1
                self._readings.append({"t": round(due, 6), "error": "timeout"})
                self.last_error = {"kind": error.kind, "message": str(error)}
                if consecutive_timeouts >= config.max_consecutive_timeouts:
                    self._failure = {"kind": "timeout", "at_s": round(due, 6), "consecutive": consecutive_timeouts,
                                     "message": str(error)}
                    break
                k += 1
                continue
            except TransportDisconnected as error:
                self._readings.append({"t": round(due, 6), "error": "disconnect"})
                self.last_error = {"kind": error.kind, "message": str(error)}
                self._failure = {"kind": "disconnect", "at_s": round(due, 6), "message": str(error)}
                break
            consecutive_timeouts = 0
            t = round(float(reading["t"]), 6)
            self._readings.append({
                "t": t, "current_raw": int(reading["current"]) & 0xFFFF,
                "bus_voltage_raw": int(reading["bus_voltage"]) & 0xFFFF, "power_raw": int(reading["power"]) & 0xFFFF,
                "mask_enable": int(reading.get("mask_enable", 0)) & 0xFFFF,
                "latency_s": round(float(reading.get("latency_s", 0.0)), 6),
            })
            last_t = t
            # A late reading skips the due times it already passed (they are gaps).
            k = max(k + 1, int(math.floor(t / period + 1e-9)) + 1)

    def stop(self) -> None:
        self._require("acquiring", "stop")
        self.transport.close()
        self.state = "stopped"

    def native_document(self) -> dict:
        config = self.config
        return {
            "format": NATIVE_FORMAT, "format_version": NATIVE_FORMAT_VERSION,
            "adapter": ADAPTER, "adapter_version": ADAPTER_VERSION,
            "device": {"model": MODEL, "i2c_bus": self.target.i2c_bus, "address": self.target.address,
                       "manufacturer_id": self._device.get("manufacturer_id"), "die_id": self._device.get("die_id"),
                       "config_register": self._device.get("config"), "instrument_ref": self.target.instrument_ref,
                       "channel_ref": self.target.channel_ref, "driver": getattr(self.transport, "driver", None)},
            "lsb": dict(LSB), "units": dict(NATIVE_UNITS),
            "settings": {"sample_rate_hz": config.sample_rate_hz, "duration_s": config.duration_s,
                         "averaging": config.averaging, "bus_conversion_time_us": config.bus_conversion_time_us,
                         "current_conversion_time_us": config.current_conversion_time_us,
                         "max_consecutive_timeouts": config.max_consecutive_timeouts} if config else None,
            "clock": {"source": self.target.clock_source, "t0_utc": self._t0_utc, "basis": "host_monotonic"},
            "calibration": self.target.calibration.to_dict(),
            "readings": list(self._readings),
            "failure": self._failure,
        }

    def finalize(self) -> dict:
        self._require("stopped", "finalize")
        self.state = "finalized"
        native = self.native_document()
        normalized = normalize(native)
        flags = normalized["flags"]
        canonical = normalized["canonical"]
        return {
            "identity": self.identity().to_dict(),
            "capability": self.discover(),
            "calibration": self.target.calibration.to_dict(),
            "native": native,
            "canonical_samples": canonical,
            "canonical_digest": digest(canonical),
            "acquisition": acquisition_status(self.config.expected_samples(), normalized["collected"], self._failure, flags),
        }

    def refused_bundle(self, error: AdapterError) -> dict:
        self.state = "finalized"
        native = {
            "format": NATIVE_FORMAT, "format_version": NATIVE_FORMAT_VERSION,
            "adapter": ADAPTER, "adapter_version": ADAPTER_VERSION,
            "device": {"model": MODEL, "i2c_bus": self.target.i2c_bus, "address": self.target.address,
                       **{k: v for k, v in self._device.items() if k in ("manufacturer_id", "die_id", "config")}},
            "readings": [], "failure": {"kind": error.kind, "message": str(error)},
        }
        expected = self.config.expected_samples() if self.config else 0
        return {
            "identity": self.identity().to_dict(), "capability": self.discover(),
            "calibration": self.target.calibration.to_dict(), "native": native,
            "canonical_samples": None, "canonical_digest": None,
            "acquisition": acquisition_status(expected, 0, {"kind": error.kind, "message": str(error)}, []),
        }
