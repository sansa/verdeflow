# VerdeFlow project status

Updated: 2026-12-01. This file is the tool-neutral handoff for contributors and coding agents. Check GitHub issues and the current branch before acting; this snapshot may be older than an active pull request.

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

## Experiment submission and inspection API (issue #21)

Project-scoped JSON endpoints to create a plan, submit a draft manifest (idempotent on identical content), accept it, start a research repetition and its first attempt (idempotent on `repetition_index`, returns stable run and attempt identifiers), list/inspect plans/manifests/runs with `page`/`per_page` pagination, and cancel a run. Submission validates the manifest `schema_version` against the supported set (`0.1.0`); full JSON Schema validation against `manifest.schema.json` is a deliberate later reconciliation step. Authorization and cross-project isolation reuse `Access::Policy` + scoped tokens, deny-by-default to `not_found`. Request/response/error/pagination shapes are in `apps/control_plane/doc/openapi.yaml`.

Checks (2026-12-01): `RAILS_ENV=test bin/rails test` — 28 runs, 107 assertions, 0 failures (9 new in `test/integration/experiment_submission_test.rb` covering lifecycle, version rejection, manifest + run idempotency, not-accepted, missing params, read-only denial, pagination, cross-project). Packwerk validate + check (no offenses/stale), boundary fixture, Zeitwerk eager-load, and RuboCop all pass. Run from `apps/control_plane` with `PGHOST=127.0.0.1 PGPORT=55432 PGUSER=verdeflow PGPASSWORD=verdeflow_dev`.

## Next work

1. Reconcile `Experiments::Manifest` JSONB validation with `manifest.schema.json` (full two-layer schema validation on submission, incl. the `canonicalization` casing: model column `RFC8785` vs document field `rfc8785`), as its own slice building on #21.
2. Build the instrument registry (#22) carrying capability descriptors, then machine identity, attempt grants, agent communication, collectors, and React UI in issue-sized slices. Agents (#25) and collectors (#27/#33) capture the observed environment fingerprint per the schema. Keep development and production deployment instructions aligned with each component.

## How to resume safely

1. Read `README.md`, this file, `AGENTS.md` (and `CLAUDE.md` for Claude agents), `doc/contributing/GITHUB_WORKFLOW.md`, and the relevant package README or design document.
2. Inspect `git status`, current branch, open PRs, and the chosen GitHub issue's acceptance criteria.
3. Use the repository's issue-linked branch convention. Use Rails generators and commands for Rails scaffolding.
4. Include an update to this file in every implementation commit with the new state, checks run, and next work. After each commit, verify the handoff is current before proceeding. Update the relevant README when its description changes, and keep issue and PR descriptions in sync.
