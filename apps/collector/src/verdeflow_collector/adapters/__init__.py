"""Meter adapter contract (issue #33) and adapters. Hardware-free: device access
goes through injected transports, so the contract and conformance fixtures run
without hardware."""
from .contract import (
    ALLOWED_UNITS, CONTRACT_VERSION, FAILURE_KINDS, FLAGS, AdapterError, AdapterIdentity, Calibration,
    ConfigInvalid, DeviceMismatch, EndOfStream, InvalidUnits, LifecycleError, MeterAdapter, TransportDisconnected,
    TransportTimeout, acquisition_status, check_units, run_acquisition,
)
from .ina260 import INA260Adapter, INA260Config, INA260Target
from .recorded import RecordedTransport

__all__ = [
    "ALLOWED_UNITS", "CONTRACT_VERSION", "FAILURE_KINDS", "FLAGS", "AdapterError", "AdapterIdentity", "Calibration",
    "ConfigInvalid", "DeviceMismatch", "EndOfStream", "InvalidUnits", "LifecycleError", "MeterAdapter",
    "TransportDisconnected", "TransportTimeout", "acquisition_status", "check_units", "run_acquisition",
    "INA260Adapter", "INA260Config", "INA260Target", "RecordedTransport",
]
