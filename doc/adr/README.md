# VerdeFlow architecture decision records

These records consolidate decisions that are already reflected in the public
architecture, implementation, and design documents. “Accepted” records the
project direction; it does not claim that every component is implemented. Each
record names the current gap and the evidence that would justify reopening it.

| ADR | Decision |
| --- | --- |
| [0001](0001-control-plane.md) | Rails modular control plane and component stack |
| [0002](0002-execution-components.md) | Target, generator, collector, and analysis boundaries |
| [0003](0003-versioned-interfaces.md) | HTTPS/JSON interfaces and contract versioning |
| [0004](0004-experiment-data.md) | PostgreSQL records and reproducible evidence storage |
| [0005](0005-deployment-topology.md) | Local development and production deployment topology |

The records are scoped to the redesign described by the [root README](../../README.md).
The earlier implementation under `doc/prototype/` is historical reference
material and is not the architecture these decisions govern.
