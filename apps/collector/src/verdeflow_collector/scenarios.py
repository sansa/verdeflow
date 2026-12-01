"""Deterministic simulated instrument readings, with injectable faults.

Produces raw readings for a simulated power meter. Faults model the failure
modes a real collector must survive: dropped samples, a drifting clock, a
mid-acquisition disconnect, and a malformed reading. Generation is deterministic
(no randomness) so results are reproducible.
"""
from dataclasses import dataclass
from typing import List, Optional, Tuple

FAULTS = (None, "missing_samples", "clock_drift", "disconnect", "malformed")


@dataclass
class CollectorConfig:
    sample_rate_hz: float
    duration_s: float
    power_w: float
    fault: Optional[str] = None

    def validate(self) -> None:
        if self.sample_rate_hz <= 0:
            raise ValueError("sample_rate_hz must be positive")
        if self.duration_s <= 0:
            raise ValueError("duration_s must be positive")
        if self.power_w < 0:
            raise ValueError("power_w must be non-negative")
        if self.fault not in FAULTS:
            raise ValueError(f"unknown fault {self.fault!r}")


def generate_raw(config: CollectorConfig) -> Tuple[List[dict], Optional[dict]]:
    """Return (raw_readings, failure_metadata). Readings are native-ish rows with
    a possibly-missing value and a per-sample quality. failure_metadata is set
    when acquisition was aborted (disconnect)."""
    dt = 1.0 / config.sample_rate_hz
    count = int(round(config.duration_s * config.sample_rate_hz)) + 1
    raw: List[dict] = []
    failure: Optional[dict] = None

    for i in range(count):
        t = i * dt
        if config.fault == "clock_drift":
            t += i * dt * 0.1  # 10% cumulative drift; monotonic but unreliable timing

        if config.fault == "disconnect" and t > config.duration_s / 2.0:
            failure = {"kind": "disconnect", "at_s": round(t, 6), "expected_samples": count}
            break

        if config.fault == "missing_samples" and config.duration_s * 0.4 <= t <= config.duration_s * 0.6:
            continue  # dropped span -> coverage gap, no fabricated row

        if config.fault == "malformed" and i == count // 2:
            raw.append({"t": round(t, 6), "power_w": None, "quality": "suspect"})  # garbage reading, kept raw
            continue

        raw.append({"t": round(t, 6), "power_w": config.power_w, "quality": "ok"})

    return raw, failure
