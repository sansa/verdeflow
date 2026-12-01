"""RecordedTransport: replays a recorded INA260 session (a native recording or a
conformance fixture) through the adapter's Transport interface, faults included.
A reading with "error": "timeout" raises TransportTimeout and "error":
"disconnect" raises TransportDisconnected, exactly as a live transport would."""
from typing import Optional

from .contract import EndOfStream, TransportDisconnected, TransportTimeout


class RecordedTransport:
    driver = "recorded-fixture"

    def __init__(self, recording: dict):
        self.recording = recording
        self._readings = list(recording.get("readings", []))
        self._index = 0
        self.configured: Optional[int] = None
        self.closed = False

    def read_identity(self) -> dict:
        device = self.recording["device"]
        return {"manufacturer_id": device["manufacturer_id"], "die_id": device["die_id"],
                "config": device.get("config_register")}

    def configure(self, config_word: int) -> None:
        self.configured = config_word

    def begin(self) -> str:
        return self.recording.get("clock", {}).get("t0_utc", "2026-12-01T00:00:00Z")

    def read_sample(self, due_s: float) -> dict:
        if self._index >= len(self._readings):
            raise EndOfStream("recording exhausted")
        reading = self._readings[self._index]
        self._index += 1
        error = reading.get("error")
        if error == "timeout":
            raise TransportTimeout(f"I2C read timed out at {reading.get('t')} s")
        if error == "disconnect":
            raise TransportDisconnected(f"I2C remote I/O error at {reading.get('t')} s (device not responding)")
        return {"t": reading["t"], "current": reading["current_raw"], "bus_voltage": reading["bus_voltage_raw"],
                "power": reading.get("power_raw", 0), "mask_enable": reading.get("mask_enable", 0),
                "latency_s": reading.get("latency_s", 0.0)}

    def close(self) -> None:
        self.closed = True
