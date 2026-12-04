"""VerdeFlow simulated meter collector: exercises the collector contract and
emits canonical sample streams without physical hardware."""
from .collector import CollectorError, SimulatedCollector, run_collection
from .scenarios import FAULTS, CollectorConfig
from .sources import (CodeCarbonSource, Pi5PmicSource, PowerJoularSource, RaplSource, UtilizationTdpSource, bundle,
                      build_canonical_stream)

__all__ = [
    "SimulatedCollector", "CollectorError", "run_collection", "CollectorConfig", "FAULTS",
    "CodeCarbonSource", "Pi5PmicSource", "PowerJoularSource", "RaplSource", "UtilizationTdpSource", "bundle",
    "build_canonical_stream",
]
