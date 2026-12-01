"""Simulated meter collector implementing the collector lifecycle contract.

Lifecycle (lab spec LAB-COL-02): discover -> validate -> prepare -> start ->
collect -> stop -> finalize. The collector preserves the raw readings and
normalizes them to a canonical sample stream
(schemas/v0.1/canonical_sample.schema.json). It emits measurement_class
"simulated" so simulated data can never be mistaken for physical evidence, and
it never reports a clean measurement when acquisition was faulty: raw output and
failure metadata remain available even when the measurement is invalid.
"""
import hashlib
import json
from typing import List, Optional

from .scenarios import CollectorConfig, generate_raw

T0_UTC = "2026-12-01T00:00:00Z"
LIFECYCLE = ("idle", "prepared", "acquiring", "stopped", "finalized")


class CollectorError(RuntimeError):
    """Raised when the lifecycle contract is used out of order."""


class SimulatedCollector:
    def __init__(self):
        self.state = "idle"
        self._config: Optional[CollectorConfig] = None
        self._raw: List[dict] = []
        self._failure: Optional[dict] = None

    # -- contract -----------------------------------------------------------
    def discover(self) -> dict:
        """Capabilities this collector declares. Simulated, power-only."""
        return {
            "measurement_class": "simulated",
            "observable": "power",
            "boundary": "process_estimate",
            "native_rate_hz": None,
            "clock": {"source": "host_utc", "alignable": True},
            "channels": [{"id": "ch_p", "quantity": "power", "unit": "W"}],
        }

    def validate(self, config: CollectorConfig) -> None:
        config.validate()

    def prepare(self, config: CollectorConfig) -> None:
        self.validate(config)
        self._config = config
        self.state = "prepared"

    def start(self) -> None:
        self._require("prepared", "start")
        self.state = "acquiring"

    def collect(self) -> None:
        self._require("acquiring", "collect")
        self._raw, self._failure = generate_raw(self._config)

    def stop(self) -> None:
        self._require("acquiring", "stop")
        self.state = "stopped"

    def finalize(self) -> dict:
        self._require("stopped", "finalize")
        self.state = "finalized"
        canonical = self._canonical_stream()
        return {
            # Meter adapter contract (#33) bundle: identity, calibration, and the
            # native evidence alongside the canonical samples.
            "identity": {"adapter": "simulated-collector", "adapter_version": "0.1.0", "model": "simulated",
                         "device_id": "sim:0", "instrument_ref": "reg:instrument/sim",
                         "channel_ref": "reg:channel/sim", "driver": None, "firmware": None,
                         "contract_version": "1.0.0"},
            "capability": self.discover(),
            "calibration": {"status": "not_applicable", "reference": None, "performed_at": None,
                            "accuracy_class": None, "notes": "simulated data"},
            "native": {"format": "verdeflow.simulated.readings", "format_version": "1.0.0",
                       "config": vars(self._config), "readings": self._raw, "failure": self._failure},
            "canonical_samples": canonical,
            "canonical_digest": _digest(canonical),
            "raw": self._raw,
            "acquisition": self._acquisition_status(canonical),
        }

    # -- internals ----------------------------------------------------------
    def _require(self, expected_state: str, op: str) -> None:
        if self.state != expected_state:
            raise CollectorError(f"cannot {op} while {self.state}; expected {expected_state}")

    def _usable_samples(self):
        clock = {"source": "host_utc", "alignable": self._config.fault != "clock_drift"}
        samples = []
        for row in self._raw:
            if row["power_w"] is None:
                continue  # malformed reading is kept in raw, excluded from canonical
            samples.append({
                "t": row["t"], "channel": "ch_p", "quantity": "power",
                "value": row["power_w"], "unit": "W", "quality": row["quality"],
            })
        return samples, clock

    def _canonical_stream(self) -> dict:
        samples, clock = self._usable_samples()
        return {
            "schema_version": "0.1.0",
            "stream": {
                "measurement_class": "simulated",
                "observable": "power",
                "boundary": "process_estimate",
                "clock": clock,
                "t0_utc": T0_UTC,
                "source": {"instrument_id": "reg:instrument/sim", "channel_ref": "reg:channel/sim",
                           "adapter": "simulated-collector", "adapter_version": "0.1.0"},
                "channels": [{"id": "ch_p", "quantity": "power", "unit": "W"}],
            },
            "samples": samples,
        }

    def _acquisition_status(self, canonical: dict) -> dict:
        config = self._config
        expected = int(round(config.duration_s * config.sample_rate_hz)) + 1
        collected = len(canonical["samples"])
        flags = []
        if config.fault == "clock_drift":
            flags.append("clock_drift")
        if config.fault == "missing_samples":
            flags.append("missing_samples")
        if config.fault == "malformed":
            flags.append("malformed_sample")

        if self._failure is not None:
            outcome = "failed"       # aborted mid-acquisition; partial raw retained
        elif collected < expected or flags:
            outcome = "partial"      # completed, but gaps / flagged readings
        else:
            outcome = "success"

        return {
            "outcome": outcome,
            "expected_samples": expected,
            "collected_samples": collected,
            "coverage_fraction": round(collected / expected, 6) if expected else 0.0,
            "failure": self._failure,
            "flags": flags,
        }


def _digest(value) -> str:
    return "sha256:" + hashlib.sha256(
        json.dumps(value, sort_keys=True, separators=(",", ":")).encode()
    ).hexdigest()


def run_collection(config: CollectorConfig) -> dict:
    """Convenience: drive the full lifecycle and return the finalize bundle."""
    collector = SimulatedCollector()
    collector.prepare(config)
    collector.start()
    collector.collect()
    collector.stop()
    return collector.finalize()
