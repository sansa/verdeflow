# VerdeFlow project status

Updated: 2026-11-30. This file is the tool-neutral handoff for contributors and coding agents. Check GitHub issues and the current branch before acting; this snapshot may be older than an active pull request.

## Decisions in force

- Public monorepo. The Rails control plane is a modular monolith enforced by Packwerk.
- Rails 8.1 is API-only. All project API controllers inherit from `Api::BaseController < ActionController::API`; React will be a separate client.
- PostgreSQL stores control-plane records and the initial experiment data. Solid Cache, Queue, and Cable use PostgreSQL-backed databases.
- Rust is planned for the host agent; Python for meter adapters and analysis. The measurement protocol and scientific core remain open source.
- The documents in `doc/prototype/` describe the former codebase and are historical references.

## Implemented on `main`

- Rails application scaffolded with Rails commands, Packwerk packages, development PostgreSQL Compose service, and a production Compose placeholder.
- Experiment plan, immutable accepted manifest, run, and attempt persistence. The accepted-manifest immutability rule exists in the model and PostgreSQL trigger.
- Apache 2.0 license, research and design documents, security architecture, and issue/branch workflow.

## Implemented in issue #20

[PR #44](https://github.com/sansa/verdeflow/pull/44), now merged into `main`, added API-only Rails mode, project memberships and role policy, revocable database sessions, scoped personal access tokens, audit events, and project-bound JSON routes. Generated HTML authentication and views have been removed. Route shapes and client integration are not yet a stable contract.

Current checks: database migration applied locally; 19 Rails tests pass; Packwerk validation, dependency checks, and boundary fixture pass; Zeitwerk eager-load check passes; RuboCop reports no offenses. Rerun these checks after material changes.

## Measurement contract (in progress)

- [Measurement protocol v0.1](protocol/MEASUREMENT_PROTOCOL.md) ([#3](https://github.com/sansa/verdeflow/issues/3)) defines the capability vocabulary, the canonical sample stream, energy-derivation rules, idle-baseline and denominator rules, and validity/coverage semantics, formalizing lab spec §10. Machine-readable schemas (`capability_descriptor`, `canonical_sample`, `result`) and four worked traces are in [`schemas/v0.1/`](../schemas/v0.1/); all examples validate and the schemas reject protocol violations (`schemas/v0.1/validate_examples.py`). This is a proposed contract, not yet a stable interface; no application code consumes it yet.
- Versioned manifest and run schemas ([#4](https://github.com/sansa/verdeflow/issues/4)) add `manifest.schema.json` (stable spine + typed plugin-payload envelope), `environment.schema.json` (observed per-host/role reproducibility fingerprint — device, OS, arch, runtime versions, energy-relevant conditions, with per-fact provenance), `run_record.schema.json` (attempt evidence referencing the accepted manifest without rewriting it), and example `plugins/`. Two-layer validation (spine + per-plugin `config`) is enforced; valid/invalid manifests and a full run record validate (`schemas/v0.1/validate_contract.py`), including rejection of an unregistered instrument kind. Versioning and compatibility rules are documented in `schemas/v0.1/README.md`. Proposed contract, not yet consumed by application code.
- [Manifest and instrument model](design/MANIFEST_AND_INSTRUMENT_MODEL.md) ([#45](https://github.com/sansa/verdeflow/issues/45)) records the design behind the above.

## Next work

Contract first. The measurement contract gates all milestone-2 implementation.

1. With the v0.1 protocol (#3) and manifest/run schemas (#4) defined, reconcile the `Experiments::Manifest` JSONB validation in the control plane with `manifest.schema.json`, then define and implement the manifest/submission API and validation (#21) in its own issue and branch.
2. Build the instrument registry (#22) carrying capability descriptors, then machine identity, attempt grants, agent communication, collectors, and React UI in issue-sized slices. Agents (#25) and collectors (#27/#33) capture the observed environment fingerprint per the schema. Keep development and production deployment instructions aligned with each component.

## How to resume safely

1. Read `README.md`, this file, `AGENTS.md` (and `CLAUDE.md` for Claude agents), `doc/contributing/GITHUB_WORKFLOW.md`, and the relevant package README or design document.
2. Inspect `git status`, current branch, open PRs, and the chosen GitHub issue's acceptance criteria.
3. Use the repository's issue-linked branch convention. Use Rails generators and commands for Rails scaffolding.
4. Include an update to this file in every implementation commit with the new state, checks run, and next work. After each commit, verify the handoff is current before proceeding. Update the relevant README when its description changes, and keep issue and PR descriptions in sync.
