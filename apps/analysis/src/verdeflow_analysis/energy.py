"""Energy derivation from a canonical sample stream (measurement protocol v0.1).

Pure functions over the canonical sample document
(schemas/v0.1/canonical_sample.schema.json). Integration is trapezoidal over the
actual timestamps; uniform spacing is never assumed. Energy counters use bounded
deltas with reset/wrap detection and are never integrated as if they were power.
"""
from typing import List, Optional, Tuple


def trapezoid(times: List[float], values: List[float]) -> float:
    """Integrate values over times using the trapezoid rule on actual intervals."""
    total = 0.0
    for i in range(len(times) - 1):
        dt = times[i + 1] - times[i]
        total += (values[i] + values[i + 1]) / 2.0 * dt
    return total


def series(doc: dict, quantity: str) -> List[Tuple[float, float]]:
    """Return [(t, value), ...] for one quantity, sorted by time."""
    rows = [(s["t"], s["value"]) for s in doc["samples"] if s["quantity"] == quantity]
    rows.sort(key=lambda r: r[0])
    return rows


def timestamps_monotonic(doc: dict) -> bool:
    """True when each quantity's samples are non-decreasing in file order.

    A backward time step signals an unusable clock; such a stream yields no valid
    energy rather than a fabricated one.
    """
    seen = {}
    for sample in doc["samples"]:
        q = sample["quantity"]
        last = seen.get(q)
        if last is not None and sample["t"] < last:
            return False
        seen[q] = sample["t"]
    return True


def counter_energy_joules(rows: List[Tuple[float, float]], wrap_modulus: Optional[float]) -> Optional[float]:
    """Sum bounded deltas of a cumulative energy counter, handling resets/wraps."""
    if len(rows) < 2:
        return None
    total = 0.0
    for i in range(len(rows) - 1):
        delta = rows[i + 1][1] - rows[i][1]
        if delta < 0:
            if wrap_modulus is not None:
                delta += wrap_modulus  # counter wrapped past its modulus
            else:
                continue  # reset: the segment across the reset is dropped
        total += delta
    return total


def gross_energy_joules(doc: dict) -> Optional[float]:
    """Gross energy in joules for the stream, dispatched on the declared observable."""
    observable = doc["stream"]["observable"]
    if observable == "power":
        rows = series(doc, "power")
        if len(rows) < 2:
            return None
        times, values = zip(*rows)
        return trapezoid(list(times), list(values))
    if observable == "raw_current_voltage":
        current = dict(series(doc, "current"))
        voltage = dict(series(doc, "voltage"))
        times = sorted(set(current) & set(voltage))
        if len(times) < 2:
            return None
        power = [voltage[t] * current[t] for t in times]
        return trapezoid(times, power)
    if observable == "energy_counter":
        counter = doc["stream"].get("counter") or {}
        return counter_energy_joules(series(doc, "energy"), counter.get("wrap_modulus"))
    return None


def covered_span_seconds(doc: dict) -> float:
    """Elapsed time between the first and last sample used for integration."""
    times = [s["t"] for s in doc["samples"]]
    if len(times) < 2:
        return 0.0
    return max(times) - min(times)
