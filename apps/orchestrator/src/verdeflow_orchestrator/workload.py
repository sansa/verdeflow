"""A simulated workload that runs under an isolation policy.

It issues requests only to its declared target and reports an honest outcome.
Any attempt to reach a forbidden interface (controller, meter) is denied by the
policy. Generation is deterministic.
"""
from dataclasses import dataclass
from typing import Optional

from .isolation import IsolationPolicy, PolicyViolation


@dataclass
class WorkloadOutcome:
    status: str          # completed | failed | cancelled
    successful_requests: int
    errors: int
    achieved_load: float  # requests per second

    def to_record(self) -> dict:
        return {
            "status": self.status,
            "exit_status": 0 if self.status == "completed" else 1,
            "successful_requests": self.successful_requests,
            "errors": self.errors,
            "achieved_load": self.achieved_load,
        }


class SimulatedWorkload:
    def __init__(self, target: str, rps: float, policy: IsolationPolicy):
        self.target = target
        self.rps = rps
        self.policy = policy

    def run(self, duration_s: float, *, touch: Optional[str] = None) -> WorkloadOutcome:
        """Drive load against the target for duration_s. If touch is given, the
        workload also attempts to reach that destination, which the policy denies
        for forbidden interfaces."""
        self.policy.check_network(self.target)  # target must be allowlisted
        if touch is not None:
            self.policy.check_network(touch)     # raises PolicyViolation for controller/meter

        requests = int(round(self.rps * duration_s))
        return WorkloadOutcome(status="completed", successful_requests=requests, errors=0, achieved_load=self.rps)

    def run_guarded(self, duration_s: float, *, touch: Optional[str] = None) -> WorkloadOutcome:
        """As run(), but a denied access becomes a failed workload with no
        successful requests rather than an exception escaping the run."""
        try:
            return self.run(duration_s, touch=touch)
        except PolicyViolation:
            return WorkloadOutcome(status="failed", successful_requests=0, errors=1, achieved_load=0.0)
