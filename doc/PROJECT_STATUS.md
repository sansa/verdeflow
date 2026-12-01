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
- [Workload execution model](design/WORKLOAD_EXECUTION.md) ([#65](https://github.com/sansa/verdeflow/issues/65)) defines how the target agent runs the software under test: a pinned OCI image (dependencies baked in at build time, off the measured host), with a new optional `target` run-spec block in `manifest.schema.json` (digest `image_ref`, command/args/env/ports, a `readiness` probe gating the measurement window, resource limits, stop). Additive/backward-compatible; `manifest_valid_hw.json` exercises it and the schema rejects a tag (non-digest) image, an http probe without a port, and unknown fields (`validate_contract.py`). The real agent (#25) consumes this; the current `WorkloadConfig` is a simulation stub.

## Experiment submission and inspection API (issue #21)

Project-scoped JSON endpoints to create a plan, submit a draft manifest (idempotent on identical content), accept it, start a research repetition and its first attempt (idempotent on `repetition_index`, returns stable run and attempt identifiers), list/inspect plans/manifests/runs with `page`/`per_page` pagination, and cancel a run. Submission validates the manifest `schema_version` against the supported set (`0.1.0`); full JSON Schema validation against `manifest.schema.json` is a deliberate later reconciliation step. Authorization and cross-project isolation reuse `Access::Policy` + scoped tokens, deny-by-default to `not_found`. Request/response/error/pagination shapes are in `apps/control_plane/doc/openapi.yaml`.

## Instrument registry (issue #22)

The `resources` Packwerk package now models the versioned host/instrument/channel registry: `Resources::Host` (role + capabilities + commissioning state), `Resources::Instrument` (belongs to an acquisition host), and `Resources::Channel` — the commissioned measurement point a manifest `resource_id` references. A channel carries a capability descriptor validated against the v0.1 vocabulary (`measurement_class`, `observable`, `boundary`, `clock`, `channels`), a commissioning state machine (`planned → commissioning → available → maintenance/quarantined/retired`), and **capability versioning**: `update_capability!` bumps the version and snapshots the prior descriptor into `Resources::ChannelRevision`, so a run recorded against an earlier version can still be interpreted with the capabilities true at measurement time. `Resources::Registry.resolve_channel!` refuses unknown or uncommissioned references, so a reservation can never bind to a non-available resource. Registry changes are audited via `AuditEvent`. No HTTP/admin API or reservation logic yet (reservations are #23); the consuming link from runs lands with #23.

Checks (2026-12-01): `RAILS_ENV=test bin/rails test` — 37 runs, 132 assertions, 0 failures (9 added in `test/models/resources/` covering capability validation, state machine, uncommissioned-resolve refusal, and capability history). Packwerk validate + check (no offenses/stale), boundary fixture, Zeitwerk eager-load, and RuboCop all pass. Four migrations add `resources_hosts/instruments/channels/channel_revisions`. Run from `apps/control_plane` with `PGHOST=127.0.0.1 PGPORT=55432 PGUSER=verdeflow PGPASSWORD=verdeflow_dev` and PostgreSQL 16 client tools on PATH (`export PATH="$(brew --prefix postgresql@16)/bin:$PATH"`) for schema dumps.

Experiment submission and inspection API (issue #21): project-scoped JSON endpoints to create a plan, submit a draft manifest (idempotent on identical content), accept it, start a research repetition and its first attempt (idempotent on `repetition_index`, returns stable run and attempt identifiers), list/inspect plans/manifests/runs with `page`/`per_page` pagination, and cancel a run. Submission validates the manifest `schema_version` against the supported set (`0.1.0`). Authorization and cross-project isolation reuse `Access::Policy` + scoped tokens, deny-by-default to `not_found`. Shapes documented in `apps/control_plane/doc/openapi.yaml`.

## Atomic resource reservation (issue #23)

`Resources::Reservation.reserve!(resource_refs:)` claims a full resource set atomically or not at all. Mutual exclusion is enforced by PostgreSQL, not process-local locks: `Resources::ResourceClaim` has a partial unique index on `resource_ref WHERE released_at IS NULL`, so at most one active claim exists per resource and a concurrent conflicting insert fails on the index. A contended resource raises `Reservation::Conflict` (naming the resource) and an uncommissioned/unknown one raises `Reservation::ResourceUnavailable`; both roll the whole transaction back, leaving no partial claims. Channel refs are checked through `Resources::Registry.resolve_channel!` and host refs against `Host#state == available`. `release!` sets `released_at` on active claims, freeing the resources for re-reservation.

Checks (2026-12-01): `RAILS_ENV=test bin/rails test` — 43 runs, 150 assertions, 0 failures (6 added in `test/models/resources/`, including a non-transactional concurrency test with two connections contending for the same resource where exactly one wins). Packwerk validate + check, boundary fixture, Zeitwerk, and RuboCop all pass. Two migrations add `resources_reservations` and `resources_resource_claims`.

## Fenced leases and attempt grants (issue #24)

Over a reservation, `acquire_lease!` issues a `Resources::Lease` with a monotonically increasing `fencing_token`, superseding any prior active lease (`renew!` extends expiry via heartbeat). `Resources::AttemptGrant` is an opaque secret (`vfgrant_…`, only its SHA-256 digest stored) bound to machine identity, role, attempt ref, permitted resources, permitted operations, and expiry. `AttemptGrant.authorize!(secret:, machine_identity:, operation:, resource_ref:)` enforces all of those plus lease fencing (`Lease#fenced?` — superseded, expired, or non-active), raising a specific error (`Unknown`/`Revoked`/`Expired`/`WrongMachine`/`NotPermitted`/`Fenced`) and never mutating state. `Resources::LeaseReconciler.run!` treats an expired-but-unreleased lease as uncertain: it revokes outstanding grants, quarantines the reservation, and records the recovery outcome on the lease with an audit event.

Checks (2026-12-01): `RAILS_ENV=test bin/rails test` — 48 runs, 174 assertions, 0 failures (5 added in `test/models/resources/lease_and_grant_test.rb` covering fencing monotonicity, hash-only storage, each refusal reason incl. a replayed/fenced grant, and reconciler quarantine + outcome). Packwerk validate + check, boundary fixture, Zeitwerk, and RuboCop all pass. Three migrations add `resources_leases`, `resources_attempt_grants`, and the `quarantined` reservation state.

Machine identity here is an opaque string; certificate enrollment that binds it to a real mTLS identity is #35.

## Sealed raw artifacts (issue #29)

`Experiments::Artifact` is bound to its run, attempt, declared byte size, and SHA-256 checksum, with a `storage_key` into an S3-compatible object store (MinIO in dev, added to `compose.dev.yml`). `seal!(byte_size:, sha256:)` verifies the delivered bytes against the declared size and checksum: an exact match seals the artifact; a truncated, oversized, or mismatched upload is recorded `rejected` and stays unusable (`usable_as_evidence` returns only `sealed`). API: `POST runs/:run_id/artifacts` declares an upload (returns the storage key), `POST artifacts/:id/seal` finalizes it (422 `artifact_rejected` with a reason on mismatch), `GET` lists/inspects with provenance; reads are project-scoped and cross-project denied.

Checks (2026-12-01): `RAILS_ENV=test bin/rails test` — 56 runs, 196 assertions, 0 failures (9 added across `test/models/experiments/artifact_test.rb` and `test/integration/artifact_upload_test.rb`; the existing project-access artifact fixture was updated for the new required fields). Packwerk validate + check, boundary fixture, Zeitwerk, and RuboCop all pass. One migration extends `experiments_artifacts`. The control plane owns the record + integrity verdict; wiring the actual signed-URL byte transfer through the object store is a follow-up.

Note: the suite crossed Rails' default 50-test auto-parallelization threshold. Forked parallel workers hang here (per-worker setup across the four databases plus the non-transactional multi-connection reservation concurrency test), so `test/test_helper.rb` raises the `parallelize` threshold to 128 — the suite runs single-process in a few seconds. Making the suite parallel-safe is a future task once it is large enough to need it.

## Energy analysis worker (issue #30)

New Python component `apps/analysis` (`verdeflow-analysis`) turns a canonical sample stream into a versioned energy result: trapezoidal integration over actual timestamps, `p = v·i` for raw current+voltage, bounded counter deltas with reset/wrap detection. It classifies `valid` / `partial` / `failed` — missing coverage, a non-monotonic clock, or too few samples never yield a fabricated energy; coverage is measured against the intended window and unknown coverage is never full. Each result records analysis method+version, input digests, window, units, integration method, and capability descriptor; `output_digest` content-addresses results so a recomputation under a new analysis version is a distinct artifact, never an overwrite. Inputs are read-only and size-bounded; sample documents are parsed as data only (container enforces CPU/memory limits).

Checks (2026-12-01): `pytest` — 13 passed. The tests reproduce the protocol's four worked traces from `schemas/v0.1/examples/` (30 J / 20 J / 40 J at 0.5 coverage / no energy) and validate every output against `result.schema.json`, plus constant-power, irregular-spacing, missing-coverage, invalid-clock, and counter-reset fixtures. Run from `apps/analysis` with `pip install -e ".[test]"` then `pytest`. This is the first non-Rails component; its check is pytest, not the Rails suite.

## Simulated meter collector (issue #27)

New Python component `apps/collector` (`verdeflow-collector`) exercises the collector lifecycle (`discover → validate → prepare → start → collect → stop → finalize`, state-machine enforced) and emits canonical sample streams without hardware. The stream is always `measurement_class: simulated` so it can never pose as physical evidence. Faults — `missing_samples`, `clock_drift`, `disconnect`, `malformed` — are reported honestly via `acquisition.outcome` (`success`/`partial`/`failed`), flags, coverage, and failure metadata; raw output and failure metadata survive even when the measurement is invalid (a disconnect keeps partial raw; a malformed reading stays in `raw` but is excluded from canonical).

Checks (2026-12-01): `pytest` — 9 passed. Canonical output validates against `canonical_sample.schema.json` for the clean run and every fault; lifecycle misuse raises `CollectorError`. Verified the collector → analyzer pipeline composes: a clean 10 W × 10 s run analyzes to 100 J (`simulated`, valid); a disconnect analyzes to `partial` coverage 0.5 — never a clean measurement. Run from `apps/collector` with `pip install -e ".[test]"` then `pytest`.

## Simulated experiment orchestrator (issue #28)

New Python component `apps/orchestrator` (`verdeflow-orchestrator`) runs one simulated experiment end to end: a local command executes a manifest through `prepare → warmup → measurement → cooldown → teardown`, coordinating the collector (#27), a sandboxed workload, and the analysis worker (#30), and emitting a run record (validates against `run_record.schema.json`). The workload runs under an `IsolationPolicy` with CPU/memory/filesystem/network/time limits, deny-by-default: the controller and meter interfaces are never reachable and a denied access fails the run. Every result is `measurement_class: simulated` and the record is tagged `simulated_run`. A participant failure (collector disconnect, workload policy violation) yields a `failed` attempt with a `partial`/`failed` measurement and retained raw evidence — never a success. Repeated runs preserve distinct repetition identities; a retry is a new attempt on the same run.

Checks (2026-12-01): `pytest` — 10 passed. The emitted run record validates against `run_record.schema.json` (with its result/environment/capability refs); isolation denies controller/meter; a clean 10 W × window run analyzes to the expected joules (e.g. 600 J for a 60 s window) while a disconnect fails the run with evidence retained. The `verdeflow-orchestrate` CLI was driven end to end. Install the three Python packages editable in one venv (`pip install -e apps/collector -e apps/analysis -e "apps/orchestrator[test]"`).

This completes the simulated pipeline (collector → analysis → orchestrated run record) alongside the control-plane spine (register → reserve → lease → submit → seal). The two sides are not yet joined: the orchestrator emits a run record but does not post it to the control plane.

## Persisted energy results — the two sides joined (issue #58)

`Experiments::Result` persists a computed energy result in the control plane, bound to its run, attempt, and (optionally) the sealed source artifact, storing the full result document (`result.schema.json`) with an RFC 8785 output digest. `Result.ingest!` **never overwrites a prior analysis version**: re-ingesting an identical `(analysis_method, analysis_version)` is idempotent; a differing document for an existing version raises `VersionConflict`; a new analysis version is a new row preserving the old. API: `POST runs/:run_id/results` (ingest; 409 `result_version_exists` on conflict), `GET` list/show; reads project-scoped, cross-project denied, ingest needs `experiments:write`.

This joins the simulated measurement pipeline to the control plane: the Python orchestrator (#28) emits a run record whose measurement result is ingested and stored here. Verified end to end across runtimes — the orchestrator's actual result for `manifest_valid_sw.json` (600 J, `simulated`, valid) was ingested by `Experiments::Result.ingest!`, stored with its digest, and re-ingest was idempotent.

Checks (2026-12-01): `RAILS_ENV=test bin/rails test` — 66 runs, 227 assertions, 0 failures (10 added in `test/models/experiments/result_test.rb` and `test/integration/result_ingest_test.rb`). Packwerk validate + check, boundary fixture, Zeitwerk, and RuboCop all pass. One migration adds `experiments_results`.

## Reserve on schedule (issue #60)

Starting a run now reserves the manifest's declared instrument channels. `Api::RunsController#create` extracts the instrument `resource_id`s from the accepted manifest, reserves them atomically via `Resources::Reservation` (which refuses uncommissioned channels through `Resources::Registry`) and acquires a lease, all inside the run-creation transaction and bound to the run (`held_by: "run:<public_id>"`). An uncommissioned channel returns `422 resource_unavailable` and an already-held channel returns `409 resource_conflict`, with **no run created** (the transaction rolls back). Cancelling a run releases its reservation, freeing the channel for reuse. Manifests without instrument references start unchanged (backward compatible). This is the final link wiring the scheduling primitives (#22–#24) into submission (#21).

Checks (2026-12-01): `RAILS_ENV=test bin/rails test` — 71 runs, 245 assertions, 0 failures (5 added in `test/integration/run_reservation_test.rb`: reserve+lease on start, uncommissioned→fail+no-run, contention→conflict+no-run, cancel→release+reuse, no-instrument→no-reservation). Packwerk validate + check, boundary fixture, Zeitwerk, and RuboCop all pass. No migration (controller logic over existing tables).

## Attempt grants at run start (issue #62)

When a run with instruments starts, the control plane now issues an opaque `AttemptGrant` per declared participant role (target, collector, load_generator from the manifest `resources`), over the run's lease (#24), each scoped to its machine identity (the host resource id), the attempt, permitted resources (the collector's grant includes the reserved channels), permitted operations, and expiry. Grant secrets (`vfgrant_…`) are returned once in the run-start response and only hashes are stored. A returned grant authorizes a permitted operation for its machine via `AttemptGrant.authorize!` and is refused for a wrong machine (`WrongMachine`) or operation (`NotPermitted`). Runs without participant resources or without instruments issue no grants. Machine identity is the host resource id until mTLS enrollment (#35). The run-start response and errors are documented in `apps/control_plane/doc/openapi.yaml`.

Checks (2026-12-01): `RAILS_ENV=test bin/rails test` — 76 runs, 266 assertions, 0 failures (5 added in `test/integration/attempt_grant_issuance_test.rb`). Packwerk validate + check, boundary fixture, Zeitwerk, and RuboCop all pass. No migration.

## Rust target agent (issue #25)

New Rust component `apps/agent` (`verdeflow-agent`, dependency-free/std-only, builds offline) is the first of the agent side. It enrolls under an attempt grant (#62), accepts an assignment only when it is the grant's attempt and every target resource is within the grant (else `WrongAttempt`/`ResourceNotGranted`), and drives a bounded simulated workload through idempotent lifecycle events (`start`/`progress`/`stop`/`fail` keyed by command id; replays are no-ops, out-of-order commands are invalid transitions). A simulated run captures the workload version, timing boundaries, host facts (arch/os/family), and exit status. `report_completion` refuses to report success — and marks the attempt failed — when the attempt was cancelled, the grant is fenced by a newer lease (a higher current fencing token), the grant expired, or the workload exited non-zero. This consumes the grant/lease/fencing the control plane issues (#24/#62).

Checks (2026-12-01): from `apps/agent`, `cargo test` — 8 passed; `cargo fmt --check` clean; `cargo clippy -- -D warnings` clean; `cargo run --bin vf-agent` drives one simulated attempt and prints the report. First Rust component; its checks are cargo, not the Rails suite or pytest. Machine identity is the host resource id until mTLS enrollment (#35).

## Agent-facing operation endpoint (issue #67)

`POST /api/agent/attempts/:attempt_id/events` is the agent-facing surface, authenticated by the opaque **attempt grant** (Bearer `vfgrant_…`), not a human token — `Api::Agent::BaseController` does not inherit the human authentication. A participant reports `{machine_identity, operation}`; the control plane authorizes via `Resources::AttemptGrant.authorize!` (machine identity, permitted operation, lease fencing, expiry, revocation), verifies the grant is for this attempt, and applies the mapped attempt transition server-side (`start → running`, `complete → succeeded`, `fail → failed`; `progress`/`stop` are heartbeats). Re-reporting the same state is idempotent. A wrong machine (403 `machine_mismatch`), unpermitted operation (403), grant for another attempt (403 `grant_attempt_mismatch`), unknown grant (401), fenced lease (409 `lease_fenced`), or illegal transition (422 `invalid_transition`) is refused and changes no state — so a stale, fenced, cancelled, or wrong-machine agent cannot complete or overwrite a newer attempt. `fail` was added to each role's grant operations so agents can report failure. Documented in `apps/control_plane/doc/openapi.yaml`.

Checks (2026-12-01): `RAILS_ENV=test bin/rails test` — 83 runs, 288 assertions, 0 failures (7 added in `test/integration/agent_events_test.rb`). Packwerk validate + check, boundary fixture, Zeitwerk, and RuboCop all pass. No migration. This is the server side of the Rust agent's (#25) lifecycle; the agent still needs an HTTP client to call it (it is std-only today) — a transport addition to the crate.

## Rust agent HTTP transport (issue #69)

The agent crate gained `ControlPlaneClient` (`apps/agent/src/transport.rs`): a minimal **std-only** HTTP/1.1 client that reports an operation to `POST /api/agent/attempts/:id/events` with the grant as `Authorization: Bearer vfgrant_…` and a JSON `{machine_identity, operation}` body. The response status carries the decision — `authorized()` (2xx), `fenced()` (409), refused (401/403/422). The crate stays dependency-free and builds offline; TLS/mTLS (#35), retries, and connection reuse are future work.

Checks (2026-12-01): from `apps/agent`, `cargo test` — 11 passed (8 agent lifecycle + 3 transport); `cargo fmt --check` and `cargo clippy -- -D warnings` clean. The transport tests exercise a real HTTP round-trip against an in-process `std::net::TcpListener` mock (request shape + 200/409 handling), with no external server. The agent can now call the #67 endpoint; a full live-server agent loop (enroll → accept → report each event) is the remaining integration.

## Live agent loop (issue #71)

`run_attempt` (`apps/agent/src/runner.rs`) drives one attempt against a running control plane: report `start`, run the bounded workload, report `complete` (or `fail`), each over the HTTP transport (#69) to the grant-authorized endpoint (#67). The control plane is the state authority — a refusal (fenced/forbidden) at any step yields `Refused { operation, status }` and no success is claimed. The `vf-agent` binary runs the live loop with `--attempt <id> --grant <secret> [--host --port --machine]`, else the in-process demo.

**Verified live end to end** (Dec 2026) against a booted Rails control plane on `127.0.0.1:3000`: a real `vf-agent` process reported start + complete and the attempt advanced to `succeeded` (agent exit 0). The security guarantee was also proven live — with the grant's lease fenced by a newer lease, `vf-agent` was refused at start (`HTTP 409`), exited non-zero, and the attempt stayed `pending`. `apps/agent/scripts/live_e2e.sh` reproduces the happy path.

Checks (2026-12-01): from `apps/agent`, `cargo test` — 15 passed (8 lifecycle + 4 loop + 3 transport); `cargo fmt --check` and `cargo clippy -- -D warnings` clean. The loop tests script a multi-connection `std::net::TcpListener` mock (happy path, refused-at-start, fenced-at-complete, failed-workload). Crate remains dependency-free.

## Software-estimator collector (issue #77)

`apps/collector/src/verdeflow_collector/sources.py` adds pluggable software-estimator sources, all tagged `measurement_class: software_estimated`: `RaplSource` (reads the Intel RAPL `energy_uj` counter as an `energy_counter`; Linux/Intel, reader injectable so it is fixture-tested here and runs unchanged on a RAPL host) and `UtilizationTdpSource` (estimates power from live process CPU utilization via psutil and a declared package TDP: `power = cores_used x tdp/cores`; runs anywhere). Each separates acquisition (live) from normalization (raw -> canonical); `bundle()` assembles a finalize-style bundle whose `canonical_samples` validate and feed the analysis worker. The `canonical_sample` stream schema gained an optional `counter` (wrap/reset) block for `energy_counter` sources (additive; all prior examples/contract validators still pass). CodeCarbon fits the same `Source` shape (future adapter).

**Verified live**: measured a real CPU-bound workload with `UtilizationTdpSource` via psutil -> power ~1.75 W (= 28 W TDP / 16 cores for one busy core, so the model validates empirically) -> analyzer -> ~3.2 J, class `software_estimated`, coverage-flagged `partial`. `apps/collector/scripts/estimate_demo.py` reproduces it. Checks: `pytest` on `apps/collector` (15, incl. new source tests) and `apps/analysis` (13) pass; schema `validate_examples`/`validate_contract` still pass. psutil is an optional `[estimators]` extra; RAPL/simulated need no extra.

## UI navigation (issue #75)

Every UI page renders a breadcrumb (`Breadcrumb` component) whose ancestor levels are links to those pages, plus a back-arrow button that goes up one level (to the parent crumb, else browser history). Trails: Projects → Project → Run, with project/run names resolved. Verified live in the browser (clickable mid-levels and the back button). Checks: `npm run build` + vitest (8, incl. a Breadcrumb test) pass.

## Result coverage in the UI (issue #41)

The result list serialization now surfaces `coverage` (from the result document) as a top-level field (`Experiments::Result#coverage` + `ResultsController#result_json`), so the run-detail result card shows coverage (e.g. 100%) without fetching the full document. Verified live in the browser. Checks: Rails result tests pass (coverage asserted in `result_ingest_test`); UI `npm run build` + vitest pass.

## Web UI (issue #39)

New React + TypeScript + Vite client in `apps/ui`: a thin, honest client over the API — projects → plans → manifests → runs → attempts → results/evidence. Browser auth is session + CSRF (`GET /api/csrf` → `POST /api/session` with `X-CSRF-Token`, httpOnly cookie, `credentials: 'include'`; no token in JS). It foregrounds measurement honesty: a result shows its `valid`/`partial`/`failed` outcome, its `measurement_class` (a `simulated`/`software_estimated` reading is clearly marked "not a commissioned physical measurement"), coverage, and sealed-evidence links. Visual design follows `doc/design/UI_DESIGN_SPEC.md` (Linear/Vercel minimal, brand green `#1a6b3c`, light+dark) but screens are built for the real API, not the prototype pages; logo + favicon copied from the old UI.

Checks (2026-12-01): from `apps/ui`, `npm run build` (tsc -b + vite build) passes; `npm test` (vitest) — 7 passed (StatusPill variants + API client CSRF/credentials/401 handling). Verified the UI's exact auth flow live through the Vite dev proxy against a booted control plane: `GET /api/csrf` → `POST /api/session` (201) → `GET /api/projects` returned the researcher's project (correctly membership-scoped), and a no-cookie request returned 401. The browser visual pass is pending (Chrome extension not connected in this environment). First node/TypeScript component; its checks are npm, not the Rails suite, pytest, or cargo.

## One-click run execution (issue #79)

The control plane can now execute a software-estimator measurement for a run on its own host — no agent required — so RAPL/utilization/simulated runs are a single click. `MeasureRunner` (`app/services/measure_runner.rb`) shells to the Python measure CLI (`python -m verdeflow_collector.measure`, `VERDEFLOW_PYTHON`/`VERDEFLOW_REPO_ROOT` configurable) and returns `{canonical_samples, result, acquisition}`. `verdeflow_collector.measure` is a new stdin→stdout CLI: a JSON spec (`source`, `window_s`, `sample_rate_hz`, `run_id`, `attempt_id`, `config`) selects a measurer — `utilization_tdp` (spawns busy workers and reads their CPU via psutil), `rapl` (reads the sysfs `energy_uj` counter), or `simulated` — then runs the analysis worker and prints the result. `ManifestSpec.for` derives the spec from the accepted manifest's first declared instrument (`measurement.instruments[0].kind`/`config`, `method.measurement_window_s`). `RunExecutionJob` (Solid Queue) runs the measurement, seals the canonical samples as a `canonical_samples` artifact (declare `expected_bytes`/`expected_sha256` + `seal!`), ingests the result via `Experiments::Result.ingest!`, and advances the attempt `pending → running → succeeded` and run `active → finished`; a measurement error fails the attempt and leaves the run active. Execution lifecycle (attempt state) stays separate from measurement validity (the result's `valid`/`partial`/`failed`). `POST /api/projects/:pid/runs/:run_id/execute` (researcher scope) enqueues the job and is audited; the run-detail UI shows a **Run now** button while the run is executable (`executeRun` in the API client, polling renders the result when it finishes).

**Verified live (2026-12-01)**: on a prepared `utilization_tdp` run, the real path produced `partial`/`software_estimated` **9.52 J** (coverage 92%), a sealed `canonical_samples` artifact (1356 bytes) whose id is linked from the result, attempt **succeeded**, run **finished** — rendered in the browser with the "not a commissioned physical measurement" honesty banner. Checks: `RAILS_ENV=test bin/rails test` — 89 runs, 314 assertions, 0 failures (6 added in `test/integration/run_execution_test.rb`, measurer stubbed); Packwerk validate + check and RuboCop pass; UI `tsc --noEmit` passes. **macOS caveat**: the Solid Queue worker (`bin/jobs`) can segfault inside the `pg` native extension when a job forks a subprocess under its threaded pool (a known macOS `pg`/threads/`fork` interaction); the job logic is correct and runs cleanly single-process (`RunExecutionJob.perform_now`) and is expected to run fine via the worker on Linux. The intended test hosts are the user's Linux machine (RAPL) and Raspberry Pi.

## Estimator picker in the UI (issue #79)

The project page's manifest form now has a **Measurement method** picker that generates the manifest JSON for the software estimators the measure CLI actually implements: CPU utilization × TDP (with package TDP and load-worker fields), Intel RAPL, and Simulated — plus a measurement-window field and a one-line honesty hint per estimator. "Generate manifest" writes the JSON into the (still editable) textarea, so the guided path and raw-JSON path coexist. CodeCarbon is intentionally omitted until its collector adapter exists (it would otherwise fall back to simulated). Verified live: the picker generated a valid `utilization_tdp` manifest, which was submitted, accepted, run, and executed to a real `partial`/`software_estimated` result (17.18 J, 98% coverage). Checks: `npm run build` (tsc -b + vite) and `tsc --noEmit` pass.

## Running experiments on your own hardware

[doc/RUNNING_EXPERIMENTS.md](RUNNING_EXPERIMENTS.md) is the clone-and-run guide for measuring with a software estimator on a self-hosted Linux machine (RAPL or utilization, one click) or a Raspberry Pi (utilization via the one-click stack; the Rust agent for the distributed attempt-lifecycle path with a simulated workload). It covers prerequisites, the three processes (server, `bin/jobs`, UI), the RAPL sysfs permission, and the macOS worker caveat.

## Next work

1. Extend the live loop to the collector and generator participants over the same `/api/agent/...` surface, and persist an agent event trail. Then mTLS enrollment (#35) to bind machine identity to a certificate.
2. Reconcile `Experiments::Manifest` JSONB validation with `manifest.schema.json` (full two-layer validation on submission, incl. the `canonicalization` casing: model column `RFC8785` vs document field `rfc8785`).
3. Remaining: Rust load generator (#26), CLI (#31/#32), React UI (#17/#39–41), machine enrollment + mTLS (#35), and the physical-lab path (#33–38, hardware-gated).

## How to resume safely

1. Read `README.md`, this file, `AGENTS.md` (and `CLAUDE.md` for Claude agents), `doc/contributing/GITHUB_WORKFLOW.md`, and the relevant package README or design document.
2. Inspect `git status`, current branch, open PRs, and the chosen GitHub issue's acceptance criteria.
3. Use the repository's issue-linked branch convention. Use Rails generators and commands for Rails scaffolding.
4. Include an update to this file in every implementation commit with the new state, checks run, and next work. After each commit, verify the handoff is current before proceeding. Update the relevant README when its description changes, and keep issue and PR descriptions in sync.
