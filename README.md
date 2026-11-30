# VerdeFlow

VerdeFlow is an open source project for measuring and studying the energy use of software. It is intended for researchers, educators, and practitioners who need reproducible experiments and inspectable results.

## Status

This repository is the starting point for a redesigned VerdeFlow. The earlier prototype is not part of this public repository. The [Rails control plane](apps/control_plane/README.md) is an API-only Rails application; React is planned as a separate client. Experiment persistence, project access control, and initial JSON routes are implemented through [issue #20](https://github.com/sansa/verdeflow/issues/20) and merged in [PR #44](https://github.com/sansa/verdeflow/pull/44).

For the exact state of the current branch, completed checks, and next work, read [Project status](doc/PROJECT_STATUS.md). This is the shared handoff for human contributors and coding agents.

## Proposed architecture

VerdeFlow will use one public monorepo with a modular control plane and separately deployed measurement components:

- **Control plane:** API-only Rails 8.1 modular monolith with Packwerk, PostgreSQL, and Solid Cache/Queue/Cable. It will own experiment manifests, resource reservations, run orchestration, access control, and result APIs.
- **Target agent:** prepares and runs the software under test on a dedicated host.
- **Load generator:** applies a declared workload from a separate host.
- **Collector:** records physical meter readings and other observations independently of the target.
- **Web UI and CLI:** create experiments, inspect data, and export results through the same public API.

An experiment manifest will record the requested workload, exact code and build inputs, hardware and meter configuration, measurement method, and analysis plan. Each run will retain the manifest, raw observations, provenance, quality flags, and derived results so others can inspect and repeat the measurement.

The measurement protocol, calculations, raw data access, and reproducibility features will remain in the open source project. A future commercial offering may add managed hosting and organization features without requiring a separate scientific core.

## Documentation

See the [documentation index](doc/README.md) for research specifications, design material, and references from the earlier prototype.

Contributors and coding agents should read [AGENTS.md](AGENTS.md), [Project status](doc/PROJECT_STATUS.md), and the [GitHub work-start convention](doc/contributing/GITHUB_WORKFLOW.md) before starting an issue or branch. Claude agents should also read [CLAUDE.md](CLAUDE.md). These files provide the shared context regardless of coding tool; the current task and acceptance criteria live in GitHub issues.

For every implementation commit, update `doc/PROJECT_STATUS.md` in that commit with the new state, checks run, and next work. After committing, verify the handoff is current before starting another change.

## Security

To report a vulnerability, follow the [security policy](SECURITY.md). Please use
private reporting and do not open a public issue for a suspected vulnerability.
The intended security design is described in
[`doc/SECURITY_ARCHITECTURE.md`](doc/SECURITY_ARCHITECTURE.md).

## License

VerdeFlow is licensed under the [Apache License 2.0](LICENSE).
