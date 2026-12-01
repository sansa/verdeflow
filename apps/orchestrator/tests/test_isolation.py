import pytest

from verdeflow_orchestrator import IsolationPolicy, PolicyViolation, ResourceLimits, SimulatedWorkload


def policy(network=("target",)):
    return IsolationPolicy(ResourceLimits(cpu_cores=1.0, memory_mb=256, time_s=60.0,
                                          filesystem=("/workspace/",), network=network))


def test_controller_and_meter_access_is_denied():
    p = policy()
    for forbidden in ("controller", "control-plane", "meter", "instrument", "logging-host"):
        with pytest.raises(PolicyViolation):
            p.check_network(forbidden)


def test_only_allowlisted_destinations_and_paths_are_permitted():
    p = policy()
    p.check_network("target")               # allowed
    p.check_filesystem("/workspace/out")    # allowed
    with pytest.raises(PolicyViolation):
        p.check_network("example.com")
    with pytest.raises(PolicyViolation):
        p.check_filesystem("/etc/passwd")


def test_time_limit_is_enforced():
    p = policy()
    p.enforce_time(10.0)
    with pytest.raises(PolicyViolation):
        p.enforce_time(61.0)


def test_workload_cannot_touch_the_controller():
    workload = SimulatedWorkload(target="target", rps=5.0, policy=policy())
    outcome = workload.run_guarded(2.0, touch="controller")
    assert outcome.status == "failed"
    assert outcome.successful_requests == 0


def test_limits_must_be_positive():
    with pytest.raises(ValueError):
        ResourceLimits(cpu_cores=0, memory_mb=256, time_s=10).validate()
