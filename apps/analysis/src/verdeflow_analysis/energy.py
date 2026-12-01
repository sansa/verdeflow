"""Energy derivation from a canonical sample stream (measurement protocol v0.1).

Pure functions over the canonical sample document
(schemas/v0.1/canonical_sample.schema.json). Integration is trapezoidal over the
actual timestamps; uniform spacing is never assumed. Energy counters use bounded
deltas with reset/wrap detection and are never integrated as if they were power.
"""
from statistics import median
from typing import List, Optional, Tuple

# An interval longer than GAP_FACTOR x the stream's typical (median) interval is a
# gap: missing data. Power and current/voltage are never integrated across a gap
# (that would interpolate energy nobody measured), and a gap is not coverage.
GAP_FACTOR = 1.5


def nominal_interval(times: List[float]) -> Optional[float]:
    """The stream's typical sampling interval: the median positive interval."""
    steps = [b - a for a, b in zip(times, times[1:]) if b > a]
    return median(steps) if steps else None


def is_gap(dt: float, nominal: Optional[float]) -> bool:
    return nominal is not None and dt > GAP_FACTOR * nominal + 1e-9


def trapezoid(times: List[float], values: List[float], skip_gaps: bool = False) -> float:
    """Integrate values over times using the trapezoid rule on actual intervals.
    With skip_gaps, intervals that are gaps contribute nothing."""
    nominal = nominal_interval(times) if skip_gaps else None
    total = 0.0
    for i in range(len(times) - 1):
        dt = times[i + 1] - times[i]
        if skip_gaps and is_gap(dt, nominal):
            continue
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
        return trapezoid(list(times), list(values), skip_gaps=True)
    if observable == "raw_current_voltage":
        current = dict(series(doc, "current"))
        voltage = dict(series(doc, "voltage"))
        times = sorted(set(current) & set(voltage))
        if len(times) < 2:
            return None
        power = [voltage[t] * current[t] for t in times]
        return trapezoid(times, power, skip_gaps=True)
    if observable == "energy_counter":
        counter = doc["stream"].get("counter") or {}
        return counter_energy_joules(series(doc, "energy"), counter.get("wrap_modulus"))
    return None


def gap_seconds(doc: dict) -> float:
    """Total time inside gaps (see GAP_FACTOR). Energy counters have none: a
    counter keeps accumulating while unread, so no energy is lost between reads."""
    if doc["stream"]["observable"] == "energy_counter":
        return 0.0
    times = sorted({s["t"] for s in doc["samples"]})
    nominal = nominal_interval(times)
    return sum(b - a for a, b in zip(times, times[1:]) if is_gap(b - a, nominal))


def covered_span_seconds(doc: dict) -> float:
    """Time actually covered by samples: first to last sample, minus gaps."""
    times = [s["t"] for s in doc["samples"]]
    if len(times) < 2:
        return 0.0
    return max(max(times) - min(times) - gap_seconds(doc), 0.0)
