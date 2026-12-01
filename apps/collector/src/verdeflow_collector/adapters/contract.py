"""The meter adapter contract (issue #33): what every physical or software meter
adapter implements, how it reports identity, calibration, native evidence, and
failures, and how acquisition problems map to measurement outcomes.

See doc/protocol/METER_ADAPTER_CONTRACT.md for the normative description. This
module is hardware-free: transports that touch real devices live with each
adapter and are injected, so the contract and its conformance fixtures run in CI.
"""
import hashlib
import json
from abc import ABC, abstractmethod
from dataclasses import asdict, dataclass, field
from typing import List, Optional

CONTRACT_VERSION = "1.0.0"

# Lifecycle (lab spec LAB-COL-02). Operations out of order raise LifecycleError.
LIFECYCLE = ("idle", "prepared", "acquiring", "stopped", "finalized")

# Measurement outcomes an acquisition can end in (protocol §1, §5).
OUTCOMES = ("success", "partial", "failed")

# Units a canonical sample may carry, per quantity. Canonical streams for
# analysis use base units (A, V, W, J); scaled units are allowed only with the
# conversion recorded in the native evidence.
ALLOWED_UNITS = {
    "current": {"A", "mA"},
    "voltage": {"V", "mV"},
    "power": {"W", "mW"},
    "energy": {"J", "Wh"},
}
BASE_UNITS = {"current": "A", "voltage": "V", "power": "W", "energy": "J"}

# Acquisition quality flags (a flagged acquisition is never a clean success).
FLAGS = (
    "missing_samples",    # a gap: a reading came later than 1.5 sample periods after the previous one
    "transient_timeout",  # a read timed out but acquisition recovered (the reading is a gap)
    "clipped",            # the device reported an overflow / out-of-range reading
    "read_latency",       # a reading took longer than half a sample period (timing uncertain)
    "clock_anomaly",      # timestamps went backwards or the clock is unreliable
    "malformed_sample",   # a reading could not be decoded (kept in native evidence only)
)


class AdapterError(Exception):
    """Base of every adapter error. `kind` is the stable failure signal name."""
    kind = "adapter_error"


class LifecycleError(AdapterError):
    kind = "lifecycle"


class ConfigInvalid(AdapterError):
    """A requested setting the device or commissioned path does not allow."""
    kind = "config_invalid"


class DeviceMismatch(AdapterError):
    """The device found is not the commissioned device (wrong model, ID, or address)."""
    kind = "device_mismatch"


class InvalidUnits(AdapterError):
    """Native data or a canonical stream declares units the contract does not allow."""
    kind = "invalid_units"


class TransportTimeout(AdapterError):
    """A read did not complete in time. May be transient."""
    kind = "timeout"


class TransportDisconnected(AdapterError):
    """The device stopped responding (bus error, unplugged). Ends acquisition."""
    kind = "disconnect"


class EndOfStream(AdapterError):
    """A finite transport (e.g. a recorded fixture) has no more readings."""
    kind = "end_of_stream"


FAILURE_KINDS = ("config_invalid", "device_mismatch", "invalid_units", "timeout", "disconnect", "lifecycle")


@dataclass
class Calibration:
    """Calibration metadata. Unknown accuracy is recorded as unknown, never as zero
    uncertainty (protocol §9); no physical-accuracy claim before calibration."""
    status: str = "uncalibrated"          # uncalibrated | factory | calibrated | not_applicable
    reference: Optional[str] = None       # e.g. the reference instrument / procedure id
    performed_at: Optional[str] = None    # UTC date of the calibration
    accuracy_class: Optional[str] = None  # declared accuracy, if known
    notes: Optional[str] = None

    STATUSES = ("uncalibrated", "factory", "calibrated", "not_applicable")

    def to_dict(self) -> dict:
        if self.status not in self.STATUSES:
            raise ConfigInvalid(f"unknown calibration status {self.status!r}")
        return asdict(self)


@dataclass
class AdapterIdentity:
    """Who produced the data. Agent, target, and instrument identities are never
    conflated (LAB-COL-04): this is the instrument and the adapter only."""
    adapter: str
    adapter_version: str
    model: str
    device_id: str                         # stable device address, e.g. "i2c-1:0x40"
    instrument_ref: Optional[str] = None   # commissioned registry instrument, e.g. reg:instrument/ina260-pi5
    channel_ref: Optional[str] = None      # commissioned registry channel, e.g. reg:channel/pi5-dc-main
    driver: Optional[str] = None           # transport / driver library and version
    firmware: Optional[str] = None         # device firmware or die revision, if the device reports one
    contract_version: str = CONTRACT_VERSION

    def to_dict(self) -> dict:
        return asdict(self)


def digest(value) -> str:
    return "sha256:" + hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def check_units(channels: List[dict]) -> None:
    """Raise InvalidUnits unless every channel's unit is allowed for its quantity."""
    for channel in channels:
        quantity, unit = channel.get("quantity"), channel.get("unit")
        if quantity not in ALLOWED_UNITS:
            raise InvalidUnits(f"unknown quantity {quantity!r} on channel {channel.get('id')!r}")
        if unit not in ALLOWED_UNITS[quantity]:
            raise InvalidUnits(f"unit {unit!r} is not a {quantity} unit (channel {channel.get('id')!r})")


def acquisition_status(expected: int, collected: int, failure: Optional[dict], flags: List[str]) -> dict:
    """The acquisition verdict every adapter reports. A failure is always `failed`;
    any shortfall or flag is `partial`; only a complete, unflagged acquisition is
    `success`. Coverage is never reported above 1."""
    flags = sorted(set(flags))
    if failure is not None:
        outcome = "failed"
    elif collected < expected or flags:
        outcome = "partial"
    else:
        outcome = "success"
    return {
        "outcome": outcome,
        "expected_samples": expected,
        "collected_samples": collected,
        "coverage_fraction": round(min(collected / expected, 1.0), 6) if expected else 0.0,
        "failure": failure,
        "flags": flags,
    }


class MeterAdapter(ABC):
    """Lifecycle every adapter implements: discover -> validate -> prepare -> start
    -> collect -> stop -> finalize, plus health(). finalize() always returns a
    bundle (see BUNDLE_KEYS), including after a failure, so native evidence and
    the failure reason are never lost (LAB-COL-05)."""

    BUNDLE_KEYS = ("identity", "capability", "calibration", "native", "canonical_samples", "canonical_digest", "acquisition")

    def __init__(self):
        self.state = "idle"
        self.last_error: Optional[dict] = None

    @abstractmethod
    def discover(self) -> dict:
        """The capability descriptor (schemas/v0.1/capability_descriptor.schema.json)."""

    @abstractmethod
    def identity(self) -> AdapterIdentity:
        """Device and adapter identity; reading it must not change device state."""

    @abstractmethod
    def validate(self, config) -> None:
        """Raise ConfigInvalid for any setting the device or commissioned path does not allow."""

    @abstractmethod
    def prepare(self, config) -> None:
        """Validate, verify the device is the commissioned one (DeviceMismatch), and configure it."""

    @abstractmethod
    def start(self) -> None: ...

    @abstractmethod
    def collect(self) -> None:
        """Acquire until the window ends or acquisition fails. Never raises for a
        device fault: faults are recorded and end acquisition (see finalize)."""

    @abstractmethod
    def stop(self) -> None: ...

    @abstractmethod
    def finalize(self) -> dict: ...

    @abstractmethod
    def refused_bundle(self, error: AdapterError) -> dict:
        """A complete `failed` bundle for an acquisition refused before it started
        (invalid config, wrong device): identity, capability, calibration, the
        native evidence gathered so far, no samples, and the failure."""

    def health(self) -> dict:
        return {"state": self.state, "last_error": self.last_error}

    def _require(self, expected: str, operation: str) -> None:
        if self.state != expected:
            raise LifecycleError(f"cannot {operation} while {self.state}; expected {expected}")


def run_acquisition(adapter: MeterAdapter, config) -> dict:
    """Drive the full lifecycle and always return a bundle. A refusal before
    acquisition (invalid config, wrong device) becomes a `failed` bundle with no
    samples rather than an exception, so callers record it like any other failure."""
    try:
        adapter.prepare(config)
    except (ConfigInvalid, DeviceMismatch, InvalidUnits, TransportTimeout, TransportDisconnected) as error:
        adapter.last_error = {"kind": error.kind, "message": str(error)}
        return adapter.refused_bundle(error)
    adapter.start()
    adapter.collect()
    adapter.stop()
    return adapter.finalize()
