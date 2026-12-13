# ADR-0002: Separate execution roles from the control plane

- **Status:** Accepted; implementation is in progress
- **Date:** 2026-12-13
- **Issue:** [#5](https://github.com/sansa/verdeflow/issues/5)

## Context

Target workloads, load generation, physical acquisition, and analysis have
different host access and trust requirements. The control plane must schedule
and authorize work without gaining arbitrary access to target machines, meter
interfaces, or uploaded artifacts.

## Decision

Keep the control plane as the authority for assignment, leases, reservations,
and run state. Participants connect to it over the machine API and act only on
their assigned attempt.

- Use a **Rust agent** for target execution and load generation on assigned
  hosts. The agent reports progress and outcomes; it does not own global run
  state or reserve resources.
- Use **Python collectors and adapters** for instrument acquisition and
  normalization into the canonical sample contract. A collector operates only
  on its commissioned instrument/channel and does not execute the submitted
  target workload.
- Use an **isolated Python analysis worker** to read sealed inputs and produce
  versioned results. It does not access device APIs, user sessions, or
  unrestricted network destinations.
- Keep the local Python orchestrator as a development/simulation path, not a
  substitute for the grant-scoped machine boundary.

Defer C++ agents. The current agent is a small, dependency-free Rust program,
while Python supplies the existing meter and analysis ecosystem. Adding a
second native-agent implementation would duplicate the assignment protocol,
lease fencing, packaging, and host-support work without a demonstrated platform
need.

## Consequences and revisit evidence

Each role can receive a narrower operating-system identity and permission set.
Rust agent and Python collector contracts must stay language-neutral and be
tested against the same protocol and fixtures. Hardware support belongs behind
collector adapters rather than in the target agent.

Reconsider C++ only if a required vendor SDK or target platform cannot be
supported through the Rust agent or Python adapter boundary, or a representative
profiling result shows the chosen implementation cannot meet a documented
resource or timing requirement. Keep a prototype, measurements, and the exact
unsupported capability as evidence.

## Current implementation

The Rust agent supports assigned target and coordinated participant work; the
Python collector and analysis packages implement the sample and result paths.
Machine enrollment with mTLS, some cross-host roles, physical commissioning,
and production isolation remain incomplete. See the [agent guide](../../apps/agent/README.md),
[collector guide](../../apps/collector/README.md), [analysis guide](../../apps/analysis/README.md),
and [security architecture](../SECURITY_ARCHITECTURE.md).
