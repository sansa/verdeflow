# VerdeFlow documentation

This folder contains current contributor guidance and documents from the earlier VerdeFlow prototype. The [root README](../README.md) describes the proposed direction for the new public project.

Start with [Project status](PROJECT_STATUS.md) for the current implementation, active issue branch, checks, and next steps. It is the handoff for human contributors and any coding agent.

## Contributing

- [GitHub work-start convention](contributing/GITHUB_WORKFLOW.md) — issues, labels, risk notes, and branch names for contributors and coding agents.

## Security design

- [Security architecture](SECURITY_ARCHITECTURE.md) — proposed identity, authorization, run grants, isolation, evidence protection, and verification requirements for the new system.

## Measurement contract

- [Measurement protocol v0.1](protocol/MEASUREMENT_PROTOCOL.md) — capability vocabulary, canonical sample stream, energy derivation, and validity rules.
- [Schemas v0.1](../schemas/v0.1/) — machine-readable JSON schemas and worked examples: measurement contract (`capability_descriptor`, `canonical_sample`, `result`), the manifest spine + typed plugin payloads (`manifest`, `plugins/`), the observed environment fingerprint (`environment`), and the run/attempt record (`run_record`), with versioning and two-layer validation rules.

## Current implementation design

- [Experiment persistence model](design/EXPERIMENT_PERSISTENCE.md) — versioned manifests, runs, and execution attempts.
- [Manifest and instrument model](design/MANIFEST_AND_INSTRUMENT_MODEL.md) — stable manifest spine with typed plugin payloads, capability descriptors, and the manifest/canonical-sample/result schema separation.
- [Workload execution model](design/WORKLOAD_EXECUTION.md) — image-digest-first execution, the manifest `target` run-spec (entrypoint, env, ports, readiness, limits), build/measure lifecycle placement, and reproducibility across heterogeneous projects.

## Architecture decisions

- [Architecture decision records](adr/README.md) — the control-plane boundary, agent and collector roles, versioned interfaces, evidence storage, and deployment topology. Each record distinguishes the chosen target from work that is not implemented yet.

## Components

- [Control plane](../apps/control_plane/README.md) — Rails API-only modular monolith.
- [Web UI](../apps/ui/README.md) — React/TypeScript/Vite client: projects → plans → manifests → runs → results, with measurement honesty foregrounded.
- [Target agent](../apps/agent/README.md) — Rust: runs a bounded workload under its assigned, grant-scoped, lease-fenced attempt.
- [Local orchestrator](../apps/orchestrator/README.md) — Python: runs one simulated experiment end to end (prepare → warmup → measure → cooldown → teardown) with workload isolation, emitting a run record.
- [Simulated collector](../apps/collector/README.md) — Python: exercises the collector lifecycle and emits canonical sample streams without hardware.
- [Energy analysis](../apps/analysis/README.md) — Python worker: canonical samples → versioned energy results per the measurement protocol.

The prototype, design, and research documents below are reference material. The prototype setup commands and code links refer to `verdeflow-old` and do not describe a working implementation in this repository. The lab specification describes intended behavior; the alignment review records what was found in the old codebase.

## Research and measurement

- [Physical measurement lab specification](research/VERDEFLOW_LAB_SPEC.md) — target lab requirements and planning baseline.
- [Lab alignment review](research/VERDEFLOW_LAB_ALIGNMENT_REVIEW.md) — evidence and gaps found in the earlier codebase.
- [Publication citation](research/verdeflow.bib) — BibTeX entry from the earlier research website.

## Interface design

- [UI design specification](design/UI_DESIGN_SPEC.md)
- [UI mockup](design/ui-mockup.html)
- [Prototype screenshot](design/assets/screenshot.png)
- [Logo assets](design/assets/verdeflow-logos/)

## Earlier prototype

- [Prototype overview](prototype/README.md)
- [Full-stack setup](prototype/SETUP.md)
- [GitHub App setup](prototype/GITHUB_APP_SETUP.md)
- [Raspberry Pi agent setup](prototype/PI_AGENT_SETUP.md)
- [Research website setup](prototype/website/README.md)
- [Sample API OpenAPI description](prototype/sample-api/openapi.yaml)

## Local restricted material

`internal/VerdeFlow_Measurement_Audit_Design_Spec.pdf` was copied locally because it is a VerdeFlow research document. It is marked **LUT Group Confidential** and is ignored by Git, so it will not be included in the public repository without a separate publication decision.

The copied prototype setup guide omits one credential-shaped line from the source file. No application code was copied.
