"""Workload isolation policy: explicit resource limits and a deny-by-default
access boundary. The workload may reach only declared destinations and paths and
never the controller or meter interfaces (security architecture: workload and
analysis isolation)."""
from dataclasses import dataclass, field
from typing import Tuple


class PolicyViolation(RuntimeError):
    """Raised when the workload attempts a denied access or exceeds a limit."""


@dataclass(frozen=True)
class ResourceLimits:
    cpu_cores: float
    memory_mb: int
    time_s: float
    filesystem: Tuple[str, ...] = field(default_factory=tuple)   # allowed path prefixes
    network: Tuple[str, ...] = field(default_factory=tuple)      # allowed destinations

    def validate(self) -> None:
        if self.cpu_cores <= 0 or self.memory_mb <= 0 or self.time_s <= 0:
            raise ValueError("cpu_cores, memory_mb, and time_s must be positive")


# Interface classes the workload must never reach, regardless of allowlist.
FORBIDDEN_DESTINATIONS = ("controller", "control-plane", "meter", "instrument", "logging-host")


class IsolationPolicy:
    def __init__(self, limits: ResourceLimits):
        limits.validate()
        self.limits = limits

    def check_network(self, destination: str) -> None:
        if destination in FORBIDDEN_DESTINATIONS:
            raise PolicyViolation(f"network access to {destination!r} is forbidden")
        if destination not in self.limits.network:
            raise PolicyViolation(f"network access to {destination!r} is not allowed")

    def check_filesystem(self, path: str) -> None:
        if not any(path.startswith(prefix) for prefix in self.limits.filesystem):
            raise PolicyViolation(f"filesystem access to {path!r} is not allowed")

    def enforce_time(self, elapsed_s: float) -> None:
        if elapsed_s > self.limits.time_s:
            raise PolicyViolation(f"time limit of {self.limits.time_s}s exceeded")

    def as_record(self) -> dict:
        return {
            "cpu_cores": self.limits.cpu_cores,
            "memory_mb": self.limits.memory_mb,
            "time_s": self.limits.time_s,
            "filesystem": list(self.limits.filesystem),
            "network": list(self.limits.network),
        }
