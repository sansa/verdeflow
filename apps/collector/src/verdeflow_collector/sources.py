"""Software-estimator measurement sources.

Each source separates **acquisition** (live reads from the OS/library) from
**normalization** (raw readings -> canonical sample rows), so the hardware-
dependent sources (RAPL) are fixture-testable and the portable estimator
(utilization/TDP) is runnable anywhere. Every source declares
measurement_class = "software_estimated": these are estimates, never commissioned
physical measurements.

Canonical rows match schemas/v0.1/canonical_sample.schema.json sample items.
"""
import datetime
import hashlib
import json
import time
from typing import Callable, List, Optional, Tuple


def _utc_now_iso() -> str:
    """UTC now with microseconds: a stream origin must be precise enough to place
    a coordinated window on it (#13/#36)."""
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def _digest(value) -> str:
    return "sha256:" + hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


# -- RAPL energy counter (Linux intel-rapl) --------------------------------------

DEFAULT_RAPL_ZONE = "/sys/class/powercap/intel-rapl:0"


def _default_rapl_reader(zone_path: str) -> Callable[[], int]:
    energy_file = f"{zone_path}/energy_uj"

    def read() -> int:
        with open(energy_file) as handle:  # read-only
            return int(handle.read().strip())

    return read


class RaplSource:
    """Reads the Intel RAPL energy counter (microjoules) as an energy_counter.
    Hardware-dependent (Linux powercap); the reader is injectable for tests."""

    def __init__(self, zone_path: str = DEFAULT_RAPL_ZONE, channel_id: str = "rapl-package",
                 wrap_modulus: Optional[int] = None, reader: Optional[Callable[[], int]] = None):
        self.zone_path = zone_path
        self.channel_id = channel_id
        self.wrap_modulus = wrap_modulus
        self._reader = reader or _default_rapl_reader(zone_path)

    def capability(self) -> dict:
        cap = {
            "measurement_class": "software_estimated",
            "observable": "energy_counter",
            "boundary": "component_rapl",
            "clock": {"source": "host_utc", "alignable": True},
            "channels": [{"id": self.channel_id, "quantity": "energy", "unit": "J"}],
            "counter": {"reset_tolerance": 0},
        }
        if self.wrap_modulus is not None:
            cap["counter"]["wrap_modulus"] = self.wrap_modulus / 1e6
        return cap

    def normalize(self, readings: List[Tuple[float, int]]) -> List[dict]:
        """readings: [(t_seconds, energy_microjoules)] -> energy samples in joules."""
        return [
            {"t": round(t, 6), "channel": self.channel_id, "quantity": "energy",
             "value": energy_uj / 1e6, "unit": "J", "quality": "ok"}
            for t, energy_uj in readings
        ]

    def acquire(self, duration_s: float, sample_rate_hz: float = 1.0) -> List[Tuple[float, int]]:
        dt = 1.0 / sample_rate_hz
        self.t0_utc = _utc_now_iso()  # the stream origin: when acquisition starts, not when it is bundled
        start = time.monotonic()
        readings: List[Tuple[float, int]] = []
        while True:
            t = time.monotonic() - start
            readings.append((t, self._reader()))
            if t >= duration_s:
                break
            time.sleep(dt)
        return readings


# -- Utilization / TDP estimator (portable) --------------------------------------

class UtilizationTdpSource:
    """Estimates power from CPU utilization and a configured package TDP, so it
    runs on any host without special hardware. Power = cores_used x (tdp_w /
    cores). Acquisition samples a target process's utilization (psutil); the
    normalization is pure and injectable for tests."""

    def __init__(self, tdp_w: float, cores: int, channel_id: str = "cpu-estimate"):
        if tdp_w <= 0 or cores <= 0:
            raise ValueError("tdp_w and cores must be positive")
        self.tdp_w = tdp_w
        self.cores = cores
        self.channel_id = channel_id

    def capability(self) -> dict:
        return {
            "measurement_class": "software_estimated",
            "observable": "power",
            "boundary": "process_estimate",
            "clock": {"source": "host_utc", "alignable": True},
            "channels": [{"id": self.channel_id, "quantity": "power", "unit": "W"}],
        }

    def power_w(self, cores_used: float) -> float:
        return cores_used * (self.tdp_w / self.cores)

    def normalize(self, readings: List[Tuple[float, float]]) -> List[dict]:
        """readings: [(t_seconds, cores_used)] -> power samples in watts."""
        return [
            {"t": round(t, 6), "channel": self.channel_id, "quantity": "power",
             "value": round(self.power_w(cores_used), 6), "unit": "W", "quality": "ok"}
            for t, cores_used in readings
        ]

    def acquire(self, duration_s: float, sample_rate_hz: float = 2.0, pid: Optional[int] = None) -> List[Tuple[float, float]]:
        import psutil  # optional dependency; only needed for live acquisition

        proc = psutil.Process(pid) if pid is not None else None
        dt = 1.0 / sample_rate_hz
        self.t0_utc = _utc_now_iso()
        start = time.monotonic()
        readings: List[Tuple[float, float]] = []
        # prime cpu_percent (first call returns 0.0)
        (proc or psutil).cpu_percent(interval=None) if proc else psutil.cpu_percent(interval=None)
        while True:
            time.sleep(dt)
            t = time.monotonic() - start
            percent = proc.cpu_percent(interval=None) if proc else psutil.cpu_percent(interval=None)
            readings.append((round(t, 6), percent / 100.0))
            if t >= duration_s:
                break
        return readings


# -- CodeCarbon host energy (optional heavy dependency) --------------------------

class CodeCarbonSource:
    """Wraps CodeCarbon's host energy accounting (CPU via RAPL + RAM + GPU models)
    as an energy_counter. CodeCarbon is a heavy optional dependency, so the energy
    reader is injectable: tests and the schema contract run without it installed,
    and the live path lazy-imports it. Offline tracker (no network) is used because
    we want energy, not a carbon-intensity lookup. Boundary is "other": a composite
    host model, not a single commissioned component."""

    def __init__(self, country_iso_code: str = "USA", channel_id: str = "codecarbon-host",
                 measure_fn: Optional[Callable[[float], float]] = None):
        self.country_iso_code = country_iso_code
        self.channel_id = channel_id
        self._measure_fn = measure_fn

    def capability(self) -> dict:
        return {
            "measurement_class": "software_estimated",
            "observable": "energy_counter",
            "boundary": "other",
            "clock": {"source": "host_utc", "alignable": True},
            "channels": [{"id": self.channel_id, "quantity": "energy", "unit": "J"}],
            "counter": {"reset_tolerance": 0},
        }

    def normalize(self, readings: List[Tuple[float, float]]) -> List[dict]:
        """readings: [(t_seconds, cumulative_energy_joules)] -> energy samples."""
        return [
            {"t": round(t, 6), "channel": self.channel_id, "quantity": "energy",
             "value": round(energy_j, 6), "unit": "J", "quality": "ok"}
            for t, energy_j in readings
        ]

    def acquire(self, duration_s: float, sample_rate_hz: float = None) -> List[Tuple[float, float]]:
        self.t0_utc = _utc_now_iso()
        energy_j = (self._measure_fn or self._run_codecarbon)(duration_s)
        # CodeCarbon reports one aggregate over the window; present it as a
        # monotonic energy counter from 0 so the analyzer derives it by delta.
        return [(0.0, 0.0), (round(duration_s, 6), max(0.0, energy_j))]

    def _run_codecarbon(self, duration_s: float) -> float:
        try:
            from codecarbon import OfflineEmissionsTracker  # optional heavy dependency
        except ImportError as error:
            raise RuntimeError(
                "codecarbon is not installed on the measuring host; install it "
                "(pip install codecarbon) or choose another estimator"
            ) from error

        tracker = OfflineEmissionsTracker(
            country_iso_code=self.country_iso_code,
            measure_power_secs=max(1, int(duration_s)),
            save_to_file=False,
        )
        tracker.start()
        try:
            time.sleep(duration_s)
        finally:
            tracker.stop()
        kwh = tracker.final_emissions_data.energy_consumed  # kWh
        return kwh * 3.6e6  # kWh -> J


# -- shared bundle builder --------------------------------------------------------

def build_canonical_stream(source, samples: List[dict], t0_utc: Optional[str] = None) -> dict:
    cap = source.capability()
    stream = {
        "measurement_class": cap["measurement_class"],
        "observable": cap["observable"],
        "boundary": cap["boundary"],
        "clock": cap["clock"],
        "t0_utc": t0_utc or _utc_now_iso(),
        "source": {"adapter": type(source).__name__, "adapter_version": "0.1.0"},
        "channels": cap["channels"],
    }
    if "counter" in cap:
        stream["counter"] = cap["counter"]
    return {"schema_version": "0.1.0", "stream": stream, "samples": samples}


def bundle(source, readings, t0_utc: Optional[str] = None) -> dict:
    """Normalize readings into a finalize-style bundle (capability, canonical
    samples, digest, acquisition)."""
    samples = source.normalize(readings)
    # The stream origin is when acquisition started (recorded by acquire()), never
    # when the bundle is built.
    canonical = build_canonical_stream(source, samples, t0_utc=t0_utc or getattr(source, "t0_utc", None))
    return {
        "capability": source.capability(),
        "canonical_samples": canonical,
        "canonical_digest": _digest(canonical),
        "raw": [{"t": t, "value": v} for t, v in readings],
        "acquisition": {
            "outcome": "success" if len(samples) >= 2 else "failed",
            "collected_samples": len(samples),
            "flags": [],
        },
    }
