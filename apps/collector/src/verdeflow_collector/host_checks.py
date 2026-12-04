"""Checks around a measurement on the acquisition host, so a run that the host
disturbed does not count as valid:

- **Throttling** (Raspberry Pi): `vcgencmd get_throttled` is read just before
  and just after acquisition. Under-voltage, frequency capping, throttling, or
  the soft temperature limit at either end, or one that occurred during the
  run, makes the acquisition partial (flag `throttled`).
- **Quiet start**: before the collector reports `start`, the agent runs
  `python -m verdeflow_collector.quiet`, which waits until the host's power has
  settled (consecutive short windows within a few percent, and optionally below
  a ceiling), up to a time limit. A run that starts on a host that never
  settled is partial (flag `not_quiet`).

Both are recorded in the run's native evidence as well.
"""
import json
import shutil
import subprocess
import sys
import time
from typing import Callable, Dict, List, Optional

# vcgencmd get_throttled bits: "now" conditions and their "has occurred" twins.
THROTTLE_NOW = {0: "under_voltage", 1: "arm_freq_capped", 2: "throttled", 3: "soft_temp_limit"}
THROTTLE_OCCURRED = {16 + bit: name for bit, name in THROTTLE_NOW.items()}

# Tests replace these.
THROTTLED_READER: Optional[Callable[[], Optional[int]]] = None
VCGENCMD_PRESENT: Optional[Callable[[], bool]] = None


def vcgencmd_present() -> bool:
    if VCGENCMD_PRESENT is not None:
        return VCGENCMD_PRESENT()
    return shutil.which("vcgencmd") is not None


def parse_throttled(text: str) -> Optional[int]:
    """`throttled=0x50005` -> 0x50005."""
    _, _, value = text.strip().partition("=")
    try:
        return int(value, 16)
    except ValueError:
        return None


def read_throttled() -> Optional[int]:
    if THROTTLED_READER is not None:
        return THROTTLED_READER()
    try:
        out = subprocess.run(["vcgencmd", "get_throttled"], check=True, capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return None
    return parse_throttled(out.stdout)


def throttle_reasons(start: Optional[int], end: Optional[int]) -> List[str]:
    """What disturbed the run: a condition active at either end, or one that
    newly occurred between the two readings."""
    reasons = set()
    for value in (start, end):
        if value is not None:
            reasons |= {name for bit, name in THROTTLE_NOW.items() if value & (1 << bit)}
    if start is not None and end is not None:
        new = end & ~start
        reasons |= {name for bit, name in THROTTLE_OCCURRED.items() if new & (1 << bit)}
    return sorted(reasons)


def throttle_record(start: Optional[int], end: Optional[int]) -> Dict:
    fmt = lambda v: None if v is None else f"0x{v:x}"  # noqa: E731
    return {"start": fmt(start), "end": fmt(end), "reasons": throttle_reasons(start, end)}


def wait_quiet(read_power: Callable[[], float], max_wait_s: float = 45.0, window_s: float = 2.0,
               rate_hz: float = 5.0, settle_pct: float = 3.0, max_w: Optional[float] = None,
               clock: Callable[[], float] = time.monotonic, sleep: Callable[[float], None] = time.sleep) -> Dict:
    """Waits until two consecutive `window_s` means of the host's power differ by
    at most `settle_pct` percent (and the last is at most `max_w`, if given), or
    until `max_wait_s`. Returns {quiet, waited_s, power_w, windows, ...}."""
    start = clock()
    previous: Optional[float] = None
    means: List[float] = []
    per_window = max(1, int(round(window_s * rate_hz)))
    while True:
        samples = []
        for _ in range(per_window):
            samples.append(read_power())
            sleep(1.0 / rate_hz)
        mean = sum(samples) / len(samples)
        means.append(round(mean, 4))
        stable = previous is not None and previous > 0 and abs(previous - mean) / previous * 100 <= settle_pct
        low_enough = max_w is None or mean <= max_w
        waited = clock() - start
        if (stable and low_enough) or waited >= max_wait_s:
            return {"quiet": bool(stable and low_enough), "waited_s": round(waited, 2), "power_w": round(mean, 4),
                    "windows_w": means[-10:], "settle_pct": settle_pct, "max_w": max_w, "max_wait_s": max_wait_s}
        previous = mean


def _rapl_power_reader(zone_path: str) -> Callable[[], float]:
    """Power from successive RAPL counter readings."""
    from .sources import _default_rapl_reader

    read = _default_rapl_reader(zone_path)
    state = {"e": read(), "t": time.monotonic()}

    def power() -> float:
        e, t = read(), time.monotonic()
        dt = max(t - state["t"], 1e-6)
        de = e - state["e"] if e >= state["e"] else e  # a wrap reads as a small value once
        state.update(e=e, t=t)
        return de / 1e6 / dt

    return power


def power_reader_for(spec: dict) -> Optional[Callable[[], float]]:
    """A live power reading for the spec's source, or None if it has none."""
    source = spec.get("source")
    config = spec.get("config") or {}
    if source == "pi5_pmic":
        from .sources import Pi5PmicSource
        return Pi5PmicSource().read_once
    if source == "rapl":
        return _rapl_power_reader(config.get("zone_path", "/sys/class/powercap/intel-rapl:0"))
    return None


def quiet_settings(spec: dict) -> Optional[Dict]:
    """The quiet-start settings: on by default for sources with a live power
    reading; `config.quiet: false` turns it off, an object overrides defaults."""
    setting = (spec.get("config") or {}).get("quiet", True)
    if setting is False or setting is None:
        return None
    settings = {"max_wait_s": 45.0, "settle_pct": 3.0, "max_w": None}
    if isinstance(setting, dict):
        settings.update({k: setting[k] for k in ("max_wait_s", "settle_pct", "max_w") if k in setting})
    return settings


def main() -> int:
    """`python -m verdeflow_collector.quiet`: the spec on stdin, the wait result on stdout."""
    spec = json.loads(sys.stdin.read() or "{}")
    settings = quiet_settings(spec)
    reader = power_reader_for(spec) if settings else None
    if settings is None or reader is None:
        json.dump({"quiet": True, "skipped": "quiet start is off" if settings is None
                   else f"no live power reading for source {spec.get('source')}"}, sys.stdout)
        return 0
    try:
        result = wait_quiet(reader, max_wait_s=float(settings["max_wait_s"]), settle_pct=float(settings["settle_pct"]),
                            max_w=None if settings["max_w"] is None else float(settings["max_w"]))
    except Exception as error:  # a failed reading must not block the run; it is recorded instead
        result = {"quiet": False, "error": f"quiet check failed: {error}"}
    json.dump(result, sys.stdout)
    return 0
