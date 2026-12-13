# VerdeFlow project status

Updated: 2026-12-13. This file is the tool-neutral handoff for contributors and coding agents. Check GitHub issues and the current branch before acting; this snapshot may be older than an active pull request.

## Decisions in force

- Public monorepo. The Rails control plane is a modular monolith enforced by Packwerk.
- Rails 8.1 is API-only. All project API controllers inherit from `Api::BaseController < ActionController::API`; React will be a separate client.
- PostgreSQL stores control-plane records and the initial experiment data. Solid Cache, Queue, and Cable use PostgreSQL-backed databases.
- Rust is planned for the host agent; Python for meter adapters and analysis. The measurement protocol and scientific core remain open source.
- The documents in `doc/prototype/` describe the former codebase and are historical references.

## Architecture decisions (issue #5)

This branch records the agreed redesign baseline in five [architecture decision records](adr/README.md): the Rails control-plane boundary; Rust agent and Python collector/analysis roles; versioned HTTPS/JSON/OpenAPI contracts; PostgreSQL records plus native and Parquet evidence in S3-compatible storage; and the local/hosted deployment topology. The records distinguish design targets from current implementation. In particular, `/api` is not a stable versioned route, MinIO is not yet wired to `EvidenceStore`, Parquet persistence is future work, and the Kubernetes production deployment remains a placeholder. This is documentation-only; no application tests or builds were run.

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

## CodeCarbon estimator (issue #77)

`CodeCarbonSource` (`apps/collector/.../sources.py`) completes the software-estimator set: it wraps CodeCarbon's host energy accounting (CPU via RAPL + RAM + GPU models) as an `energy_counter` with `boundary: other` (a composite host model, not a commissioned component), presenting the window's aggregate energy as a monotonic counter from 0 so the analysis worker derives it by delta. CodeCarbon is a heavy optional dependency: the energy reader is injectable (tests and the schema contract run without it), the live path uses `OfflineEmissionsTracker` (no network — energy, not carbon lookup) and lazy-imports it, and a missing package yields a clean "codecarbon is not installed" message rather than a traceback. Wired through the measure CLI (`source: "codecarbon"`, caught so any measurer failure is a JSON error + non-zero exit), `ManifestSpec`, and the UI estimator picker; new `[codecarbon]` extra in `pyproject.toml`. **Verified live** with the real package: a 1 s window produced `valid`/`software_estimated` **85.37 J** via `counter_delta`, full schema validation. Checks: `pytest` on `apps/collector` — 18 passed (3 added); Rails `run_execution_test` and UI `npm run build` pass. (The `apps/analysis` suite needs `referencing` installed — a pre-existing env dep, unrelated to this change.)

## Running experiments on your own hardware

[doc/RUNNING_EXPERIMENTS.md](RUNNING_EXPERIMENTS.md) is the clone-and-run guide for measuring with a software estimator on a self-hosted Linux machine (RAPL or utilization, one click) or a Raspberry Pi (utilization via the one-click stack; the Rust agent for the distributed attempt-lifecycle path with a simulated workload). It covers prerequisites, the three processes (server, `bin/jobs`, UI), the RAPL sysfs permission, and the macOS worker caveat.

## Device commissioning + agent connectivity (issue #22)

The surface for *setting up devices* and *seeing agents connected* over the existing registry models. **Registry API** (`Api::Registry::*`, lab-global — read for any authenticated user, write for a lab operator / system admin from a browser session): `GET /api/registry/devices` returns the host → instrument → channel tree with commissioning state and each channel's latest authorized agent contact; `POST /api/registry/{hosts,instruments,channels}` commission, and `channels/transition` drives a channel to `available`. **Agent connectivity:** `resources_attempt_grants.last_seen_at` is stamped on every authorized agent event (so a channel shows which machine last reported and when), `GET /api/projects/:pid/runs/:run_id/agent_events` returns a run's agent activity timeline from the audit log, and `GET /api/session` returns the current user + `lab_admin`. **UI:** a new **Devices** page (`/devices`) renders the tree with state pills, last-seen, lifecycle controls, and a commissioning form (gated on `lab_admin`); the run page gains an **Agent activity** timeline.

Verified live in the browser: commissioned a `reg:host/pi-5-lab` → `INA260` → `reg:channel/pi5-dc-main` (hardware_measured · raw_current_voltage · dc_rail) to **available**, then a collector agent presenting its grant reported `start` + `collect` — surfacing as "last agent contact 16s ago · reg:host/pi-5-lab" on Devices and as the run's Agent-activity timeline. Checks: 86 Rails tests pass (3 added in `test/integration/registry_admin_test.rb`), Packwerk + RuboCop clean; UI `npm run build`, `tsc --noEmit`, and vitest (8) pass. One migration adds `last_seen_at`. Persistent machine enrollment / heartbeat and mTLS (#35) remain future work — connectivity today is per-attempt via the grant.

## First real RAPL measurement on Linux (issue #85 prep)

First VerdeFlow measurement on real hardware: on a Linux host (Intel Core Ultra 5 335, `intel-rapl:0` = `package-0`) the one-click path (commissioned `reg:channel/package-0` as `software_estimated` · `energy_counter` · `component_rapl` → RAPL manifest → Run now) produced `valid` / `software_estimated` **14.29 J** over a 5 s idle window (~2.9 W), coverage known 1.0, with a sealed `canonical_samples` artifact. New `apps/collector/scripts/rapl_demo.py` reproduces it standalone via the same `RaplSource` → `bundle` → `analyze` path, measuring an idle and a generated-load phase (live: 15.0 J / 3.0 W idle vs 158.0 J / 31.6 W under 4 busy workers, 10.5x); it passes the zone's `max_energy_range_uj` as the counter wrap modulus and exits 2 with the `chmod` hint when the counter is unreadable. Checks: script run live on the package and `core` zones, plus the missing-zone and permission-denied paths. Setup gaps found on this host (not yet in the quickstart): Ruby 3.3.5 via rbenv, a venv for the externally managed system Python, the RAPL `chmod` needing a real terminal for sudo, the Devices form defaulting to a DC-meter capability, and the one-click RAPL manifest not passing `wrap_modulus`.

## Agent-side real measurement (issue #85) — on `feature/85-mb-agent-real-measurement`

Two grant-authenticated agent endpoints (`Api::Agent::MeasurementsController`, in `doc/openapi.yaml`): `GET /api/agent/attempts/:id/measurement_spec?machine_identity=` (collector grant, operation `prepare`) returns the `verdeflow_collector.measure` stdin spec (`ManifestSpec` now carries the manifest instrument's `channel_ref`); `POST /api/agent/attempts/:id/measurements` (collector grant, operation `finalize`, resource = the manifest's channel) takes `{machine_identity, measurement: {canonical_samples, raw}}`. The control plane **does not trust the agent's result**: it requires the stream's `source.channel_ref` to be the manifest channel and its `measurement_class`/`observable`/`boundary` to equal the commissioned channel capability (so a collector cannot upgrade estimated data to `hardware_measured`), seals `canonical_samples` and `native_samples` artifacts (`MeasurementEvidence`, now shared with `RunExecutionJob`), and recomputes the result from the exact sealed bytes via `AnalysisRunner` (`python -m verdeflow_analysis.cli`, new `--canonical-artifact-digest`). In one transaction it ingests the result, succeeds the attempt, finishes the run, and releases the run's reservation; an analysis failure (503) seals nothing and leaves the attempt running. Fenced (409), expired/wrong-machine/non-collector (403), not-running (422) refusals record no result; re-upload after finalize is idempotent. Python: the measure CLI stamps `channel_ref` into the stream `source` and returns `raw`; analysis copies the stream's `adapter`/`adapter_version` into result provenance.

**Verified live on real RAPL** (Linux, `reg:channel/package-0`, curl standing in for the agent): start → spec → local measure → upload gave `valid` / `software_estimated` **12.51 J** / 5 s, coverage 1.0, provenance `RaplSource 0.1.0` with the sealed canonical digest, both artifacts sealed, reservation released, audit `agent:start` → `agent:finalize`. Checks: Rails 103 tests (11 new in `test/integration/agent_measurement_test.rb`), Packwerk + RuboCop clean; `pytest` collector 20 (2 new, `tests/test_measure.py`) and analysis 14 (1 new). Pre-existing gap noted: the `complete`/`fail` agent events do not release a run's reservation (only cancel and this finalize path do).

**Rust agent:** `vf-agent --measure` (`run_measured_attempt`, `apps/agent/src/runner.rs`) drives prepare (fetch spec) → `start` → `collect` → local measure (`CommandMeasurer::python`, new `src/measure.rs`, spec on stdin, output passed through unparsed so the crate stays std-only) → upload (`finalize`); a failed measurement reports `fail`, any refusal yields no success. The transport gained `measurement_spec` / `submit_measurement` over a shared request helper, chunked-body decoding, and no longer truncates a body containing a blank line. **Verified live with the real agent** on this Linux host: RAPL `reg:channel/package-0` → `valid` / `software_estimated` **12.32 J** / 5 s, coverage 1.0, run finished, agent timeline `start` → `collect` → `finalize`; utilization × TDP `reg:channel/cpu-util-main` → `partial` / `software_estimated` 19.60 J (coverage 0.94; the attempt still succeeds, execution and validity kept separate); re-running on the finished attempt is refused (`start` 422) and a wrong machine is refused at `prepare` (403), both exit non-zero. Checks: `cargo test` 25 (8 new in `tests/measure_test.rs`, 2 new transport), `cargo fmt --check`, `cargo clippy --all-targets -D warnings` clean. Neither the Rust nor the Python suites run in CI (only `rails.yml`). Provenance: the result records `adapter`/`adapter_version` and the sealed canonical digest; the channel is in the sealed canonical stream's `source.channel_ref` (the v0.1 result schema has no channel field).

## Manifest run history in the UI (issue #40, slice) — on `feature/40-mb-plan-run-history`

Runs were saved but unreachable in the UI once you left the run page: the plan view listed manifests only, and the run page was reachable only from the redirect after **Start run**.

- **API:** `GET /api/projects/:pid/manifests/:id/runs` now returns, per run, `attempt_count`, `latest_attempt_state`, and a `latest_result` summary (`measurement_outcome`, `measurement_class`, `gross_energy_j`, `coverage`; null before a result exists), loaded in one query for the page. Documented in `doc/openapi.yaml`.
- **Manifest page:** manifest rows in the plan view are now clickable and open a new **manifest page** (`/projects/:pid/manifests/:id`).
- **Stat cards:** runs (finished / in progress); valid results out of results (partial / failed); mean gross energy; spread (sample SD, CV, min–max); and mean power over the manifest window. Energy statistics use **valid runs only** (`src/stats.ts`): partial and failed runs are counted but never averaged in, and SD needs 2 or more valid runs. A non-hardware class shows the "not a commissioned physical measurement" banner.
- **Runs table and actions:** the page lists the manifest's runs (state, attempt, outcome, class, energy, coverage), each opening its run page, alongside Accept / Start run and the manifest content.
- **Navigation:** the run page breadcrumb is now Projects › Project › Plan › Manifest › Run, and `?plan=<id>` reopens a plan when navigating back.
- **Formatting:** energy and coverage formatting is shared (`src/format.ts`).

Verified against the live dev DB: the RAPL manifest r1 has 4 valid runs, giving mean 11.81 J, SD ±1.67 J (CV 14.1%, range 10.79–14.29 J), and 2.36 W over the 5 s window. Checks: Rails 105 tests (2 new, `test/integration/run_history_test.rb`), RuboCop + Packwerk clean; UI `tsc --noEmit`, vitest 16 (8 new: `format.test.ts`, `stats.test.ts`), and `npm run build` pass. Lint has 7 warnings, 2 new on the manifest-loading effects; they are the same `set-state-in-effect` pattern as the existing pages, not errors. The page was not visually checked in a browser this session (browser tools off). Remaining in #40: run cancellation and participant views.

## Retained evidence bytes + manifest raw-data export (issue #10, slice) — on `feature/10-mb-persist-evidence-bytes` (stacked on the #40 branch)

**Gap closed:** `seal!` used to record size, SHA-256 and `storage_key`, but no code path wrote the bytes. Every run before this change keeps only digests of its samples. Those samples are unrecoverable; the full result documents remain.

- **`EvidenceStore`** (`app/services/evidence_store.rb`) stores bytes on local disk under `VERDEFLOW_ARTIFACT_ROOT` (default `apps/control_plane/storage/`, gitignored; `tmp/evidence` in test), keyed by `storage_key`. It writes atomically and read-only, and refuses keys outside `artifacts/<uuid>`. An S3/MinIO backend can implement the same `write!`/`read` later.
- **Sealing:** `MeasurementEvidence.seal!` writes the bytes, reads them back, and seals against the size and digest **of the bytes as stored**. If they don't match, the artifact is `rejected` and `NotRetained` is raised, so no result is computed from unretained evidence. On the agent upload this returns 503 `evidence_not_retained`; on the one-click job the attempt fails.
- **Native readings:** the one-click job now also stores `native_samples` (raw counter readings) like the agent path.
- **Export:** `GET /api/projects/:pid/manifests/:id/export` (experiments:read + artifacts:read; denied → 404; audited `manifest:export`; in `doc/openapi.yaml`) returns a ZIP built by `ManifestExport`. It contains README.txt, manifest.json, runs.csv (one row per run: states, outcome, class, observable, boundary, gross energy J, mean power W, coverage, window, analysis version, result digest, evidence status), and `runs/run-NNN-<id>/` holding every result version plus `canonical_samples.json` / `native_samples.json` **only when the stored bytes still match the sealed digest**. runs.csv marks each `retained` / `not_retained` / `integrity_mismatch` / `none`. Gems: `rubyzip` (already locked via selenium) and `csv` (leaves Ruby's default gems in 3.4).
- **UI:** an **Export raw data** button on the manifest page fetches the ZIP; an error is shown rather than saved as the file.

**Verified live** on the RAPL manifest r1: runs 1–4 export as results + `not_retained`; new one-click runs 5 and 6 (12.28 J / 10.27 J, `valid`) include 26 canonical samples (J) and 26 native `energy_uj` readings, stored read-only. Checks: Rails 114 tests (9 new: `test/services/evidence_store_test.rb`, `measurement_evidence_test.rb`, `test/integration/manifest_export_test.rb`, plus job and agent retention assertions), RuboCop + Packwerk clean; UI tsc, vitest 18 (2 new), build pass. Remaining in #10: an S3/MinIO backend, Parquet samples, and retention/backup policy for `storage/`.

## Project creation + Members page (issue #91, first slice) — on `feature/91-mb-project-creation-members-page`

#91 tracks making user and project administration usable without the console. Remaining gaps: user creation/invitation, setting the `lab_operator`/`system_admin` flags from the UI, personal-token / password-reset / account pages, researcher ownership, project `lab_operator` actions, and production SMTP.

This slice:
- **Project creation:** `POST /api/projects` (browser session only; a personal token gets 403 `browser_session_required`; a blank name gets 400) creates a project and makes the creator its `project_maintainer` in one transaction, audited as `project:create`.
- **Caller's role:** `GET /api/projects` and `/projects/:id` now return the caller's `role`, and show returns `can_manage_members`, via the new `Access::Policy#role`.
- **Memberships API**, still maintainer or system admin from a browser session:
  - **List:** adds `lab_operator_approved`, `you`, and `created_at`, plus the assignable `roles`.
  - **Add:** an unknown email gets 404 `user_not_found` and creates no account; an existing member gets 422 `already_member`; `lab_operator` still requires the user's lab-operator approval.
  - **Last maintainer:** demoting or removing the last `project_maintainer` gets 422 `last_maintainer`, checked under a lock on the project.
- **UI:**
  - **Projects page:** a create form and a "Your role" column.
  - **Project page:** a role pill and a **Members** button for maintainers.
  - **Members page** (`/projects/:id/members`): add by email with a role, change role inline (lab operator is selectable only for approved accounts), remove with confirmation, and a role legend.
- **Docs:** projects and memberships are now documented in `doc/openapi.yaml`.

Verified live through the UI proxy as the seeded user: create → maintainer; add `colleague@verdeflow.local` as viewer; unknown email refused; removing the only maintainer refused. A dev-only `colleague@verdeflow.local` account was created via the console for this check. Checks: Rails 124 tests (10 new in `test/integration/project_administration_test.rb`), RuboCop + Packwerk clean; UI tsc, vitest 20 (2 new), and build pass. The lint warning count is 8: one new instance of the existing `set-state-in-effect` load pattern, no errors.

## Invitations (issue #91, second slice) — on `feature/91-mb-member-invitations`

People without an account can now be invited to a project.

**Model and migration:** `Invitation` (access package, table `invitations`).
- Stores the project, the inviter, the email, and the role (`viewer` / `researcher` / `project_maintainer`; never `lab_operator`, since a new account is not an approved lab operator).
- Only a SHA-256 of the `vfinv_…` secret is stored.
- Expires after 7 days. Has `accepted_at` / `revoked_at` and a unique partial index giving at most one open invitation per project and email.
- `structure.sql` was regenerated with the dev container's `pg_dump` 16 to match the server. The host's 18.6 adds unrelated churn; keep that in mind when dumping on this host.

**API** (maintainer or system admin, browser session):
- `GET/POST /api/projects/:pid/invitations`. Creating one returns `invite_url` **once** and an `email` status of `sent` / `failed` / `unconfirmed`. An email with an account gets 422 `account_exists`. Re-inviting the same email replaces the open invitation.
- `DELETE /api/projects/:pid/invitations/:id` revokes.

**API for the invitee** (no account; rate-limited; the secret in the JSON body, never the path):
- `POST /api/invitation/lookup` returns the email, role, project, inviter, and expiry.
- `POST /api/invitation/accept` creates the user, adds the membership, closes the invitation, and starts a session, in one locked transaction.
- An unknown, expired, revoked, or used invitation gets 404 `invitation_invalid`, indistinguishably.
- If an account appeared meanwhile, 409 `account_exists`.

**Mail:** `InvitationsMailer` is sent synchronously, because a queued job would persist the secret link in the job queue. The link base is `VERDEFLOW_UI_URL` (`config.x.ui_url`, default `http://localhost:5173`).

**Passwords:** `User` now requires at least 12 characters, which also applies to password resets.

**UI:**
- **Members page:** when Add hits an unknown email, it offers "Invite as <role>". The link is then shown once with a Copy button and an honest email-status note. A Pending invitations table has Revoke.
- **New `/invite` page:** works signed in or out. It reads the secret from the `#fragment`, previews the invitation, sets a password with checks, and on success drops the secret from the address bar, refreshes the session, and opens the project.

**Logging:** request logs filter the token and passwords. Development logs email bodies, including the link, at debug level; production logs at `info`, which does not include them.

**Verified live** through the UI proxy:
- **Inviter:** invite a new address; the link base is correct after a server restart picked up the new config.
- **Invitee:** a separate signed-out session looked up the invitation; a short password was refused; accepting signed it in as a researcher of the project; a reuse was refused (404).
- **Revoke** worked.
- Dev-only accounts created: `newperson@verdeflow.local` (accepted) and a revoked invitation for `second-invitee@verdeflow.local`.

Checks: Rails 134 tests (10 new in `test/integration/invitations_test.rb`), RuboCop + Packwerk clean; UI tsc, vitest 21 (1 new), build, and lint pass, with lint unchanged at 8 warnings.

Remaining in #91: setting the `lab_operator`/`system_admin` flags from the UI, personal-token / password-reset / account pages, researcher ownership, project `lab_operator` actions, and production SMTP (plus a real mail `from` address; `ApplicationMailer` still uses `from@example.com`).

## Completing user administration (issue #91) — on `feature/91-mb-complete-user-admin`

**Admin user management:**
- **Disabled accounts:** `users.disabled_at`. `User#disable!` ends the account's sessions and revokes its tokens. A disabled account is refused at sign-in (403 `account_disabled`, only after a correct password), by session cookies, by personal tokens, by password reset, and by `Access::Policy`.
- **API:** `GET /api/admin/users` and `PATCH /api/admin/users/:id`, for system admins from a browser session. They list accounts with their flags and memberships, set `lab_operator` / `system_admin`, and disable or enable accounts. Changes are audited as `user:update`.
- **Refusals:**
  - your own admin removal or disabling yourself: `cannot_change_self`;
  - leaving no active system admin: `last_system_admin`, checked under a lock on the admin rows;
  - withdrawing lab-operator approval while the account holds a project `lab_operator` role: `lab_operator_memberships`, listing the projects.
- **UI:** `/api/session` returns `system_admin`. System admins get a **Users** sidebar page (filter by email, flag checkboxes, Disable / Enable with confirmation).
- **Verified live:** disabling ends an existing session (401) and refuses sign-in, and enabling restores access. This needed a server restart after the migration: a server started before it still writes without the new column.

**Self-service:**
- **Password reset:**
  - The email now links to the UI's `/reset-password#<token>`; the token is generated when the mail job renders, so it is never a job argument.
  - The new `POST /api/password_reset/complete {token, password, password_confirmation}` replaces `PUT /api/password_resets/:token`, which carried the token in the logged request path.
  - A completed reset ends every session and revokes every token, and the link works once. Requests for unknown emails are accepted silently.
- **Account API** (browser session):
  - `PATCH /api/account/password` needs the current password (rate-limited, audited) and ends your other sessions.
  - `GET /api/account/sessions` lists your active sessions; `DELETE /api/account/sessions/:id` ends one, including the current one.
- **UI:**
  - **Signed-out pages:** `/forgot-password`, always the same message, so it never reveals whether an email has an account; and `/reset-password`, which drops the token from the address bar after use.
  - **Login page:** a "Forgot password?" link.
  - **Account page** (topbar): change password; signed-in sessions with End or Sign out; personal access tokens per project, with scopes, a 7/30/90-day expiry, the secret shown once with Copy, and Revoke.
- **Verified live through the UI proxy:** reset 202 → complete 204 → reuse refused (422); sign in with the new password; sessions listed; password change refused with a wrong current password and accepted with the right one; token created.
- **Restarts:** the dev `bin/jobs` worker was restarted so the reset email picks up `config.x.ui_url`. A worker started before that setting renders `{}` as the link base.

**Researcher ownership:**
- **Recording:** `experiments_plans.created_by_id` is set when a plan is created.
- **Backfill:** a data migration recovers the creator of existing plans from their audited `plan:create` event. All 3 dev plans got their creator back; plans with no such event stay maintainer-only.
- **Check:** `Api::BaseController#authorize_plan_owner!` guards every experiment write: manifest create / update / accept, run start / cancel / execute, artifact declare / seal, and result ingest. Researchers may change only plans they created. Project maintainers and system admins may change any (new `Access::Policy#manage_experiments?`). A refusal is 403 `not_plan_owner`, audited as `experiments:own`.
- **Plan JSON:** gains `created_by` and `can_write`.
- **UI:** the plan list gets an Owner column. The authoring and Accept / Start run / Run now actions are hidden where you can't write, with a note saying who can.
- **Test fixtures** now set the writing researcher as the plan creator.

**Production email:** `config/initializers/mail_delivery.rb` reads `VERDEFLOW_SMTP_ADDRESS` / `_PORT` (587) / `_USERNAME` / `_PASSWORD` / `_AUTHENTICATION` / `_DOMAIN` and `VERDEFLOW_MAIL_FROM` (the sender; it was `from@example.com`). Mail link hosts follow `VERDEFLOW_UI_URL`.
- **With SMTP:** SMTP delivery with STARTTLS, and delivery errors are raised, so invitations report `sent` or `failed`.
- **Without SMTP:** production does not attempt delivery (invitations report `unconfirmed`); development keeps its own settings.
- **Checks:** `test/initializers/mail_delivery_test.rb` (6), plus a production-mode runner check of both cases.

**Lab-operator actions:** moved to the meter epic #86. There are no lab actions (commissioning paths, power control) for `Access::Policy#operate_lab?` to guard yet.

Checks for this branch: Rails 162 tests (admin 10, account 6, ownership 6, mail 6 new), RuboCop + Packwerk clean; UI tsc, vitest 22, and build pass (lint at 11 warnings, all the existing `set-state-in-effect` load pattern). Projects, memberships, invitations, admin, account, and reset endpoints are documented in `doc/openapi.yaml`. Dev data: `newperson@verdeflow.local` had its password reset and changed during live checks.

## Email settings in the admin UI and secrets in Rails credentials (issue #95) — on `feature/95-mb-admin-email-settings`

**Secrets in Rails credentials.** Per-environment credentials `config/credentials/<env>.yml.enc` + `<env>.key` (or `RAILS_MASTER_KEY`), gitignored; every installation owns its own.
- **`bin/setup-credentials <env>`** creates the key and adds any missing `secret_key_base` and Active Record encryption keys, never overwriting. `bin/setup` runs it for development and test, and CI for test.
- **Production:** run it once and supply `RAILS_MASTER_KEY`. `compose.prod.yml` now requires `VERDEFLOW_RAILS_MASTER_KEY` instead of `SECRET_KEY_BASE`, and the Kubernetes notes are updated.
- **Fallback SMTP and sender:** now come from credentials (`smtp:` / `mail_from:`) instead of the `VERDEFLOW_SMTP_*` / `VERDEFLOW_MAIL_FROM` environment variables merged in #94. `VERDEFLOW_UI_URL` stays an environment variable (not a secret).
- **Dev side effect:** the dev `secret_key_base` now comes from credentials, so existing browser sessions and pending reset links from before were invalidated.

**Admin email settings.** `MailSetting`, a single row (`mail_settings`), stores host, port, STARTTLS, username, the password (`encrypts :smtp_password`, keys in credentials, never serialized), authentication, HELO domain, and sender.
- **Precedence:** `OutgoingMail` resolves the source when each message is built: database > credentials > none. `ApplicationMailer` applies saved settings in an `after_action`, so changes need no restart and delivery errors are raised. The default sender follows the resolved source.
- **Invitation status:** invitation `email` status uses the resolved source.
- **API** (system admin, browser session): `GET` / `PATCH` / `DELETE /api/admin/mail_settings` and `POST /api/admin/mail_settings/test` (rate-limited).
  - The password is write-only (`password_set`, `password_readable`): blank keeps it, and `clear_password` removes it.
  - Changes are audited without values. Test-email errors are scrubbed of the password.
- **UI:** a **Settings** page (sidebar, system admins) with a status line showing which source applies, the form, Remove saved settings, and Send test email.

**Verified live** with a throwaway local SMTP sink:
- Saving switched the source from `none` to `database` without a restart.
- The test email arrived with `AUTH PLAIN`, the saved sender, and the right recipient, and the API reported `sent`.
- The password appears in no log or API response, and is stored only as ciphertext.
- The dev settings were removed afterwards.

Checks: Rails 172 tests (11 new in `test/integration/mail_settings_test.rb`; mail initializer tests now read credentials), RuboCop, Packwerk, and Zeitwerk clean; UI tsc, vitest 22, and build pass.

## Meter adapter contract and INA260 fixtures (issue #33) — on `feature/33-mb-meter-adapter-contract`

The first physical meter is a **TI INA260 on a Raspberry Pi**.

- **Contract:** [`doc/protocol/METER_ADAPTER_CONTRACT.md`](protocol/METER_ADAPTER_CONTRACT.md) defines the native→canonical adapter contract:
  - the lifecycle (`finalize` always returns a bundle, and a refusal before start is a complete `failed` bundle);
  - identity, units, and clock basis (the INA260 is host-timestamped; current and voltage share each `t`);
  - calibration metadata (no accuracy claim before calibration);
  - native evidence, kept on failure and re-normalizable;
  - the failure signals and how each maps to acquisition and result outcomes.

  It also records the INA260-on-Pi constraints: device registers, IDs, and LSBs (to confirm at commissioning); `smbus2` (MIT) chosen over Adafruit CircuitPython/Blinka; Raspberry Pi OS with I2C via `i2c-dev`, run unprivileged in the `i2c` group; access limited to the commissioned bus and address; timing on Linux; and high-side series wiring with the Pi 5 USB-PD power-path caveat.
- **Code** (`apps/collector/src/verdeflow_collector/adapters/`, hardware-free):
  - `contract.py`: `MeterAdapter`, the error taxonomy, `acquisition_status`, and `run_acquisition`.
  - `ina260.py`: identity check, config validation (refuses a rate faster than averaging × conversion times; default settings reproduce the datasheet default register `0x6127`), two's-complement decoding, and a lifecycle over an injected `Transport` with timeout and disconnect policy. Late reads become gaps.
  - `recorded.py`: `RecordedTransport`, which replays native recordings.
  - `conformance.py`: `check_bundle`, `check_renormalization`, and `run_fixture`.
- **Schemas:** `plugins/instrument.ina260-1.0.0` (acquisition settings only; a manifest setting the I2C address is rejected) and `native/ina260_recording-1.0.0`, plus a valid and an invalid example manifest.
- **Fixtures** (`apps/collector/conformance/ina260/`, from `make_fixtures.py`), all at 5.1 V and 0.8 A, 5 Hz for 2 s:
  - clean capture: success, 8.16 J;
  - reverse current: −8.16 J;
  - transient timeout: partial;
  - persistent timeout and disconnect: failed with no energy, native data kept;
  - 0.8 s gap: partial, 4.90 J over 60% coverage;
  - overflow: partial, clipped;
  - slow read: partial;
  - wrong device: failed with no samples;
  - wrong units: rejected.

  The simulated collector passes the same `check_bundle` with every fault, so the contract is proven on two shapes (hardware raw I·V and simulated power).

**Measurement-validity fix found by the fixtures.** Analysis used to integrate straight across gaps and ignore clipped samples and the collector's verdict. A 0.8 s gap therefore came out `valid`, 8.16 J, and a disconnect came out `partial` with energy. Analysis is now **0.2.0**:
- gaps (any interval over 1.5 × the median interval) are excluded from integration and coverage for power and current/voltage streams; energy counters are exempt;
- clipped samples make a result `partial`;
- `analyze(..., acquisition=)` caps the outcome: a failed acquisition is a `failed` result with no energy, and a partial one is at least `partial`. The verdict is recorded in a new optional `result.acquisition` block (a minor, additive schema change).

The analysis CLI takes `--acquisition`. The measure command passes it, and so does the agent upload path (`AnalysisRunner`). Earlier results keep their analysis version 0.1.0; a recompute creates a new version row.

Checks: collector `pytest` 61 (41 new), analysis 20 (6 new), Rails 172; `validate_contract` 6/6 and `validate_examples` 8/8; RuboCop clean. A live `AnalysisRunner` check: a failed acquisition gives `failed` with no energy. **Left for #34:** the live `smbus2` transport, on-hardware qualification against a reference, disconnect and reattach on hardware, and the `ina260` measure source / agent path on the Pi.

## INA260 live transport and qualification tooling (issue #34, code part) — on `feature/34-mb-ina260-live-transport`

The code is ready for the hardware; the qualification run on the Pi is still to do.

- **Live transport:** `adapters/smbus_transport.py` (`SMBusTransport`, new `[ina260]` extra with `smbus2` 0.6, MIT).
  - Byte-swaps the INA260's big-endian registers over SMBus words, and verifies the configuration by reading it back.
  - Settles for one conversion period before `t0`, then paces and times reads.
  - Maps kernel errors: timeout/busy → `TransportTimeout`; remote I/O, no device, or a missing bus → `TransportDisconnected`; missing permission → `ConfigInvalid`.
  - Opens only the commissioned bus and address.
  - Checked against the real `smbus2` 0.6.1 API on this host. Its `/dev/i2c-1` is laptop hardware: opening it is refused for permission (the clear error), and no device was probed.
- **Measure source:** `source: "ina260"` runs a real acquisition and returns the native recording for sealing. A refused device (wrong ID, no connection) is an explicit error.
- **Registry:**
  - `resources_instruments.connection` (jsonb, a migration), validated for driver `ina260`: an I2C bus of 0–255, an address of 0x40–0x4F, an optional host clock source, and unknown fields dropped.
  - The registry API and Devices page set and show it (driver select, bus and hex address).
  - `ManifestSpec` merges the commissioned `device` (connection), `calibration`, and `instrument_ref` into the spec, discards those keys from the manifest's own config, and uses the manifest's `sample_rate_hz`.
- **Qualification tooling:**
  - `adapters/qualification.py` (`summarize`, `compare` against a reference with a tolerance, `record` keeping the native recording).
  - `scripts/ina260_bench.py` (`probe`, `measure`, `disconnect-drill`).
  - The procedure in [`doc/protocol/INA260_QUALIFICATION.md`](protocol/INA260_QUALIFICATION.md): prerequisites and wiring (including the Pi 5 USB-PD check), identity, a static reference check with a ±2 % default tolerance, timing and coverage, disconnect and reattach, end-to-end through the agent, and recording the calibration.
- **Restart:** the dev server must restart after the migration before commissioning with a connection.

Checks: collector `pytest` 81 (20 new: transport with a fake SMBus and clock, the measure command, qualification), Rails 176 (4 new: ManifestSpec, registry connection), RuboCop and Packwerk clean; UI tsc, vitest 22, and build pass. **Remaining for #34 (needs hardware):** run the procedure on the Pi with a reference instrument, then record the calibration in the registry.

## CI for every suite (issue #99) — on `chore/99-mb-ci-test-suites`

`rails.yml` was the only workflow, and it triggers only on control-plane paths. PRs touching only the agent, collector, analysis, orchestrator, schemas, or UI therefore ran **no** checks; #97 and parts of #98 were verified only locally. New workflows, each triggered on its own paths and on pushes to `main`:

- **`agent.yml`:** `cargo fmt --check`, `cargo clippy --all-targets -D warnings`, and `cargo test` (25).
- **`python.yml`:** editable installs of analysis, collector, and orchestrator with their `[test]` extras, then:
  - `pytest` for each (20 / 81 / 10);
  - `validate_contract.py` and `validate_examples.py`;
  - a check that `conformance/ina260/make_fixtures.py` reproduces the committed fixtures, so a fixture can't silently drift from its generator.
- **`ui.yml`:** Node 24, then `npm ci`, `tsc --noEmit`, `vitest`, `build`, and `lint`.

Checks: the Python job was reproduced locally in a fresh virtualenv (all green), and the agent and UI steps were run locally.

## Release a run's reservation on agent complete/fail (issue #100) — on `fix/100-mb-release-reservation-agent-terminal`

Until now, an attempt that ended through the agent events endpoint (`complete` → succeeded, `fail` → failed) left the run `active` and its channel reservation **active**. The next run on that channel was then refused with `resource_conflict` until the lease expired.
- **`RunConclusion.conclude!(attempt)`:** once an attempt is terminal, it moves the run to `finished` (succeeded) or `failed`, and releases the run's active reservations, in one transaction. It is idempotent.
- **Who calls it:** the agent events endpoint, after a `complete` or `fail` report, and the agent measurement upload (which previously did this inline).
- **What doesn't trigger it:** a fenced or invalid report raises before it runs, so nothing is released.
- **Failed runs:** an agent-failed run is concluded as `failed`. Grants are per attempt, so no agent could drive a retry attempt anyway.

Checks: Rails 179 tests (3 new in `agent_events_test.rb`; the two release tests fail without the fix), RuboCop and Packwerk clean.

## Cross-host coordination, first slice (issues #13/#36) — on `feature/36-mb-coordinate-attempt-participants`

[`doc/protocol/CROSS_HOST_COORDINATION.md`](protocol/CROSS_HOST_COORDINATION.md). Participants on separate hosts coordinate one attempt; the expected participants are the roles its grants were issued to.
- **Event record:** new append-only `experiments_participant_events` (role, machine, operation, `source_utc` on the participant's clock, `received_at`, `rtt_s`, `command_id`).
- **`Coordination` service:** derives acknowledgements, each host's clock relation, the measured window, and the verdict:
  - clock relation: offset = received − source, with uncertainty = the participant's reported round-trip time, or unknown (never zero);
  - window: the target's own `start`/`stop`, mapped onto the control-plane clock.
- **Rules** (`Api::Agent::EventsController`):
  - no `start` until every participant has acknowledged (`prepare`; 409 `participants_not_ready`);
  - the target can't start until every collector is acquiring (409 `collector_not_acquiring`);
  - duplicate `command_id`s change nothing;
  - late reports after the attempt concluded are refused (409 `attempt_concluded`);
  - `stop` or `complete` before `start` is refused;
  - the attempt succeeds only when every participant has completed (the collector by uploading); `fail` from any participant fails it, and the run concludes and frees its channel (#100).
- **Result caps at finalize:** a participant failure or missing acknowledgement → `failed`; an incomplete window or an unknown clock relation → `partial`.
- **Windowed analysis (0.3.0):** analysis integrates only inside the window mapped onto the collector's stream (`window_offsets`, CLI `--window-start-s` / `--window-end-s`), with interpolated edges that never cross a gap. Result timestamps keep sub-second precision.
- **API and UI:** `GET /runs/:id/coordination`, and a Coordination card on the run page.
- **Rust agent:** the clock module and `report_with` (source time, round-trip time, command id). The target goes prepare → start (retry until ready) → workload (`--workload-seconds`) → stop → complete; the collector goes prepare → spec → start → collect → measure → upload. `--ready-timeout` sets the wait.
- **Stream-origin bug fixed:** software sources stamped `t0_utc` when the bundle was built (after acquisition, whole seconds). The window then fell before the stream; the first live cross-host run was (honestly) `failed`. Sources now record `t0` at acquisition start with microseconds.

**Verified live:** two `vf-agent` processes as two hosts on this machine.
- A collector measured real RAPL for 8 s, and a target ran a 3 s busy workload once the collector was acquiring.
- Offsets were about 56 / 63 ms, and the window was 3.085 s ± 51 ms.
- The result was `valid`, 23.47 J over exactly the window (7.61 W).
- `apps/agent/scripts/live_e2e.sh` still passes, after its grant gained `prepare` and `stop`.

Checks: Rails 187 (8 new in `coordination_test.rb`; the agent and registry tests now acknowledge first), RuboCop + Packwerk clean; analysis 24 (4 new), collector 82 (1 new), cargo 28 (clock + loop readiness tests), fmt and clippy clean; UI tsc, vitest 22, build. **Next slice (#36):** a watchdog that fails attempts whose participants go silent, releases the reservation, and quarantines a channel whose cleanup is uncertain.

## Coordination watchdog, teardown, and quarantine (issue #36) — on `feature/36-mb-coordination-watchdog`

`CoordinationWatchdog` runs as the recurring `CoordinationWatchdogJob`, every 30 s in development and production (`config/recurring.yml`). It only touches agent-grant attempts.
- **What it catches:** an expired lease (`lease_expired`); a pending attempt past `VERDEFLOW_WATCHDOG_READY_TIMEOUT_S`, default 600 s (`participants_never_started`); and a running attempt with no report for its window plus `VERDEFLOW_WATCHDOG_GRACE_S`, default 120 s (`participant_silent`).
- **Recovery:** fail the attempt, revoke its grants, conclude the run as failed, and record a `control` participant event and a `watchdog:fail` audit.
- **Teardown vs quarantine:** the channel is freed when nothing was acquiring, and quarantined when a collector started but never finalized or the lease expired. `Reservation#quarantine!` now releases its claims (so they never block forever) and moves its channels to `quarantined`, which a lab operator recovers on the Devices page.
- **Bug found and fixed:** `Resources::LeaseReconciler` existed but was never scheduled, and it quarantined unconditionally. Releasing a reservation never ended its lease, so every cleanly finished run's lease would have quarantined its channel once it expired; the dev DB had three such leases on `package-0` and `cpu-util-main`. The reconciler now quarantines only active reservations, and closes the rest as `recovery_outcome: released`. Leases are deliberately left active on release, so agents retrying a final report still get an idempotent answer.

**Verified live** with the real scheduler and a 5 s grace: a silent coordinated run on a drill channel was failed about 40 s after going silent (`participant_silent`, both roles, drill channel quarantined). The three stale leases were closed as `released`, and `package-0` and `cpu-util-main` stayed available. The drill channel is retired.

Checks: Rails 196 (9 new in `coordination_watchdog_test.rb`; both stale-lease tests fail with the reconciler fix removed), RuboCop and Packwerk clean.

## Manifest validation on submission (issue #105) — on `feature/105-mb-validate-manifests-on-submission`

Decision: **instruments strict, spine light**.
- **Enforcement:** `ManifestValidator` (with the `json_schemer` gem, MIT, JSON Schema 2020-12) validates on manifest **create, update, and accept**. A failure is 422 `invalid_manifest` with `[{path, message}]` JSON-pointer errors, and nothing is stored or accepted. Accept re-validates, so an old invalid draft can't be accepted.
- **Layer 1:** `manifest.schema.json`, loosened for v0.1 (a minor, backward-compatible change):
  - only `schema_version` and `measurement` are required, so estimator runs without a workload validate;
  - every other spine field is validated when present, and unknown top-level fields are rejected;
  - instrument `resource_id` is optional;
  - `plan_id` and `revision`, if present, must match the record; `canonicalization`, if present, is the schema's `rfc8785`. This resolves the old casing note: the model column stays `RFC8785`.
- **Layer 2:** every instrument and workload block names a registered plugin and version, and its `config` passes that plugin schema; unknown kinds or versions are refused, with the known versions listed.
- **Plugin schemas:** new `utilization_tdp`, `codecarbon`, and `simulated` 1.0.0, and **`rapl` 1.1.0** (`zone_path` / `channel_id` / `wrap_modulus`, as implemented; 1.0.0 kept).
- **Schema location:** read from `<repo>/schemas/v0.1` (the same repository-root assumption as `MeasureRunner`; override with `VERDEFLOW_SCHEMAS_DIR`). Missing schemas raise `SchemasMissing` rather than skipping validation.
- **UI:** sends each plugin's `schema_version` and lists failing fields when a manifest is refused.

**Verified live:** UI-style utilization, CodeCarbon, and simulated manifests were accepted. A missing `schema_version` and a negative TDP were refused with field paths. A RAPL 1.1.0 manifest was accepted and run through Run now (`valid`, 10.05 J).

Checks: Rails 209 (13 new in `manifest_validation_test.rb`; experiment-submission and ownership tests now submit valid manifests), RuboCop and Packwerk clean; `validate_contract.py` 9/9, with the Ruby validator agreeing on every example; UI tsc, vitest 22, and build pass.

## Load generator gating and heartbeats (issue #36) — on `feature/36-mb-load-generator-gating-heartbeats`

Completes the two "not yet" items of cross-host coordination ([protocol](protocol/CROSS_HOST_COORDINATION.md) v1.1.0).
- **Load generator gating:**
  - it may `start` only once the target is running (409 `target_not_running`);
  - the target may not `stop` while a started load generator has not stopped (409 `load_still_applied`);
  - with a load generator, **the load period (its own start/stop) is the measured window**, with its clock offset and uncertainty; the window reports `defined_by`;
  - if the load generator never stops, the result is capped `partial` (`window_incomplete`).
- **Grant bug fixed:** the load generator's grant lacked `complete`, so an attempt with a load generator could never succeed (completion required it). Its grant now has `complete` and `progress`, and every role has `heartbeat`.
- **Heartbeats:**
  - **Reporting:** a new `heartbeat` operation, each with its own `command_id`. Heartbeats are refused once the attempt has concluded, so agents stop. They are summarized per participant (count, `last_report_at`) in the coordination summary rather than listed, and are excluded from the clock-uncertainty bound.
  - **Watchdog:** a participant that sends heartbeats and has not completed is failed after `VERDEFLOW_WATCHDOG_HEARTBEAT_TIMEOUT_S` (default 30 s) without a report, as `heartbeat_missed`, naming only that participant. Agents without heartbeats keep the window-plus-grace rule.
- **Rust agent:**
  - **Load generator:** `run_load_attempt` (`--load-seconds`; the load is a timed phase until #26).
  - **Heartbeats:** a scoped background thread (`--heartbeat-interval`, default 5 s, `0` disables) covers the target's workload and stop wait, the collector's measurement, and the load phase. It stops at the first refusal, and the lock is released during reports.
  - **Retries:** "not yet" refusals now include `target_not_running` and `load_still_applied`.
  - **Bug fixed during testing:** a lost wakeup would have held a fast phase for a whole heartbeat interval.

**Verified live** with three `vf-agent` processes (collector on real RAPL, target, load generator; 2 s heartbeats):
- **Load generator gating:** the window was the load period, 3.095 s ± 43 ms, and the result was `valid`, 25.45 J. The attempt succeeded once all three completed.
- **Kill drill:** with the target killed mid-workload, the watchdog recorded `heartbeat_missed` with `silent: [target]` about 50 s later (window plus grace would have been 128 s). `package-0` stayed available.

**UI:** the run page's Coordination card shows each participant's last report and heartbeat count, and which role defined the window.

Checks: Rails 217 (5 new in `load_generator_coordination_test.rb`, 3 new watchdog heartbeat tests); RuboCop and Packwerk clean; cargo 32 (4 new loop tests), fmt and clippy `-D warnings` clean; UI tsc, vitest 22, and build pass; `apps/agent/scripts/live_e2e.sh` still passes.

## Project and device status cards (UI) — on `feature/mb-project-device-status-cards`

The Projects and Devices pages are now responsive card grids, each card with a small colour-coded status dot (`StatusDot`). The dot carries a tooltip and screen-reader label, pulses only for in-progress states, and respects reduced motion.
- **Projects:** a card per project shows its name, your role, and counts of plans, runs, and members. The dot is blue while a run is in progress, otherwise green, red, or amber for the last run finished, failed, or cancelled, and grey with no runs. `GET /api/projects` now returns `activity` for each project (`plans`, `runs`, `active_runs`, `members`, `last_run_state`, `last_run_at`), computed with a few grouped queries rather than one per project.
- **Devices:** a card per instrument (the physical device), showing the instrument, its host, and its I2C address. The dot summarizes its channels, most urgent first: quarantined red, maintenance amber, commissioning blue, available green, otherwise grey. Each channel line has its own dot, state, last agent contact, capability, and the operator's transition buttons. Hosts are never moved out of `planned` in the UI, so a host-state dot would always be grey; that is why the dot is channel-based.
- **Shared helpers:** the status vocabulary moved to `components/status.ts` (`variantFor`, `projectStatus`, `deviceStatus`), shared by `StatusPill` and `StatusDot`.

Checks: Rails 218 (1 new project-activity test), RuboCop clean; UI tsc, vitest 27 (5 new), build, and lint at the existing baseline. Checked in light and dark mode with headless Chrome screenshots.

## Plan detail page and status legends (UI) — on `feature/mb-plan-detail-page-status-legend`

- **Status legend:** a compact key (`StatusLegend`) explains what the dots mean, wherever they appear:
  - run activity (in progress, last run finished/failed/cancelled, no runs) on Projects, the project page's plans, and the plan page's manifests;
  - channel states on Devices.
- **Plan detail page** (`/projects/:id/plans/:planId`):
  - stat cards: manifests (accepted and draft), runs (in progress), valid results (partial and failed), and the valid rate;
  - a card per manifest, with a status dot, state, instruments, window, digest, runs, outcome counts, and mean energy ± SD over valid results only; plus Accept / Start run;
  - the new-manifest editor, moved here from the project page.
  Old `?plan=` links redirect to the new page, and the manifest and run breadcrumbs point to it.
- **Project page:** plans are cards with a status dot, manifest and run counts, last run, and owner. Manifests no longer appear on the project page.
- **API:**
  - `GET /plans` returns `activity` per plan; `GET /plans/:id` adds plan `activity` and per-manifest `instruments`, `measurement_window_s`, and `activity` (`PlanActivity` service, with grouped queries);
  - outcome counts use each run's latest result, and energy uses valid results only;
  - there is no plan-wide mean energy, since manifests may measure different things.
- **Refactor:** the estimator templates moved to `manifestTemplates.ts`, and `activityStatus` replaces `projectStatus`.

Checks: Rails 220 (2 new in `plan_activity_test.rb`), RuboCop clean; UI tsc, vitest 28 (1 new), build, and lint at baseline. Checked with headless Chrome screenshots of Projects, a project, a plan, and Devices against the dev data.

## Run stat cards, runs on the plan page, and draft actions (UI) — on `feature/mb-run-stats-draft-actions`

- **Run page stat cards:**
  - the run's state, the latest result's outcome, gross energy, mean power, window and coverage, and attempts with wall time;
  - quality flags, when present;
  - the result card below is now a compact per-analysis record, rather than repeating the figures.
  The results list returns `mean_power_w`, `window_duration_s`, and `quality_flags` from each result document.
- **Runs are visible again:** the plan page lists every run across its manifests, newest first (run, repetition, manifest, state, outcome dot, energy, started), and each row opens the run. Manifest cards link "View runs →" to the manifest page.
- **Draft actions:**
  - a draft manifest can be **edited** in place (the plan page's editor switches to "Editing draft #n"; PATCH, which already existed) or **discarded** (new `DELETE /manifests/:id`, drafts only, plan owner, audited `manifest:discard`; an accepted manifest returns 422 `manifest_not_draft`);
  - an accepted manifest, being immutable, offers **Duplicate as draft**;
  - the same actions are on the manifest page, which links back with `?edit=` / `?duplicate=`.
  There is no "reject" state: the plan owner both drafts and accepts, so a draft they don't want is discarded.

Checks: Rails 225 (4 new in `manifest_drafts_test.rb`, 1 new result-summary test), RuboCop and Packwerk clean; UI tsc, vitest 28, and build pass; lint gains one warning of the existing data-loading-in-effect kind. Checked with headless Chrome: the plan page with runs and draft actions, Edit switching the editor to "Editing draft manifest #2", and the run page's stat cards.

## Run filters and themed controls (UI) — on `feature/mb-run-filters-themed-controls`

- **Runs filter bar** (`RunsTable`, shared by the plan and manifest pages): filters by start date, run state, outcome (including "no result yet"), measurement class, and latest attempt state. It shows "Showing n of m runs", and Clear filters resets them; filtering is client-side (`runFilters.ts`). The plan table gains the attempt, class, and coverage columns.
- **Date range picker** (`DateRangePicker`, `dateRange.ts`):
  - presets: today, yesterday, last 7 or 30 days, this month, all dates;
  - a Monday-first month calendar: pick a start then an end day (previewed on hover), or "Just this day";
  - arrow-key navigation, and today marked;
  - local calendar days, inclusive.
- **Themed dropdowns** (`Select`): an ARIA select-only combobox (arrow keys, Home/End, type-ahead, Escape, disabled options with hints, optional icons such as status dots). It replaces all 11 native `<select>`s (account tokens, mail settings, members' roles, devices, estimator).
- **Themed confirmations** (`ConfirmProvider` / `useConfirm`): a modal `alertdialog` that focuses Cancel first, keeps Tab inside, and cancels on Escape or a backdrop click; destructive actions show a red, named confirm button. It replaces all 7 `window.confirm` calls.

There are no new dependencies. Checks: UI tsc, vitest 36 (8 new in `controls.test.tsx`), build, and lint at baseline. Checked with headless Chrome in light and dark mode: the filter bar, the open date picker mid-range, the open outcome dropdown, a filtered table, and the Disable-user dialog (cancelled).

## Real HTTP load in the load generator (issue #26, first slice) — on `feature/26-mb-http-load-generator`

- **Agent** (`src/load.rs`):
  - with `--load-url http://host:port/base` (`--load-paths`, `--load-concurrency`), the load generator's phase sends real GET requests: closed-loop workers, one HTTP/1.1 keep-alive connection each, responses read exactly (Content-Length or chunked);
  - non-2xx responses and transport errors are counted, not fatal;
  - its `complete` reports a summary as `detail`: requests, ok, errors, req/s, and latency p50/p95/p99/max;
  - without `--load-url`, the phase is an idle baseline.
- **Control plane:** events accept an optional `detail` object (at most 4 KB, otherwise 422), stored in the event payload. The coordination summary exposes the load generator's `load` and each event's `detail`.
- **UI:** the run page's Coordination card shows "Load applied": requests, throughput, latency, and gross energy per request.

**First external workload: Spring PetClinic REST** (fork `sansa/spring-petclinic-rest`, built from source as `petclinic-rest:local`, H2 profile, container capped at 2 CPUs / 1 GB; Dockerfile kept outside the repo).
- **Setup:** plan "PetClinic REST: idle vs HTTP load (RAPL)": RAPL `package-0`, a 75 s collector window, and a 60 s load phase (8 workers over `/api/owners`, `/vets`, `/pettypes`, `/specialties`). Idle and loaded runs alternated, 3 of each, after a 30 s JVM warm-up; every run was a coordinated three-agent attempt on this host.
- **Results:** all valid, 0 request errors.
  - Idle: 110.4 J ± 19.5 per 60 s (1.84 W).
  - Loaded: 371.9 J ± 81.3 (6.17 W), at 1224, 2113, and 2156 req/s; the first loaded run was still warming the JIT.
  - **Net energy per request: 2.38 mJ** (2.37 / 2.18 / 2.59).
- **Caveats:**
  - RAPL measures the whole CPU package, including the load generator itself (same host) and background activity;
  - n = 3 per condition;
  - software-estimated, not a commissioned physical measurement.

Checks: Rails 227 (2 new: load detail recorded and shown; oversize detail refused), RuboCop and Packwerk clean; cargo 35 (3 new in `load_test.rs`: keep-alive reuse with both framings, errors counted, URL parsing), fmt and clippy `-D warnings` clean; UI tsc, vitest 36, and build pass.

## Manifest-driven load series (issue #26) — on `feature/26-mb-manifest-driven-load-series`

The manifest is now the single source of truth for a load test ([`doc/protocol/LOAD_SERIES.md`](protocol/LOAD_SERIES.md)).

**1. Workload in the manifest:** `http_load` **1.1.0** describes the request mix:
- `target_url` (http only), `requests[]` (each with name, method, path, JSON body, headers, and weight), `concurrency`, and `timeout_s`;
- `method.warmup_s` and `method.measurement_window_s` (the load period), and the new `method.baseline: "idle"`; `repetitions` and `ordering` are used;
- cross-field rules: an http_load workload needs a target and a load generator; a baseline needs a load generator.
The collector acquires for warm-up + window + 15 s (`ManifestSpec.acquisition_s`, also used by the watchdog).

**2. The load generator reads the manifest:**
- `GET /api/agent/attempts/:id/load_spec` (load generator grant only) returns the serialized mix, with `mode: idle` for baseline runs;
- `vf-agent --load-generator` fetches it (new std-only JSON reader `src/json.rs`), reports `warmup` (gated on the target running, a new grant operation), sends untimed warm-up load, then `start`, the window, `stop`, and `complete`, with overall and **per-request** stats;
- the mix supports any method, JSON bodies, headers, and weights; the grant can come from `VF_AGENT_GRANT`.

**3. Series:**
- New `experiments_series` table, plus run columns `series_id`, `series_position`, `condition` (load or baseline), and `baseline_run_id`.
- `POST /manifests/:id/series` builds the plan (repetitions, each paired with an idle baseline when asked; pair order alternates, or is shuffled from `ordering.seed`) and `SeriesExecutionJob` runs it one run at a time.
- Each coordinated run starts three local `vf-agent` processes (`AgentLauncher`, local-lab mode); one-click estimator runs are executed in place.
- A run whose agents exit without concluding is failed and frees its channel. The loaded run is linked to its repetition's baseline, `cooldown_s` is honoured, and Cancel stops after the run in progress.
- `RunStarter` was extracted from the runs controller and is shared with the job.

**4. Results together:**
- `RunMetrics`: per run, the condition, load summary, mean power, and window; net power = loaded − baseline power, net energy = net power × window, and net energy per request.
- Exposed in the runs API and run page, and as new `runs.csv` columns (condition, baseline, load and latency, net).
- Manifest page: a **Series** card (Run series, progress cells, Cancel) and a **Load test** card (throughput, latency p50/p95/p99, error rate, loaded vs baseline power, net energy per request ± SD, net power, per-request table).
- Idle baselines are kept out of the energy statistics.
- Runs table: condition column and filter, plus req/s and net/request columns.
- Plan page: an "HTTP load test (coordinated)" template (target URL, concurrency, warm-up, window, repetitions, baseline, channel picked from the registry); load-test manifests offer **Run series** instead of Start run.

**Verified live: PetClinic REST** (container; mix GET owner/1 ×4, vets ×2, pettypes ×2, specialties ×1, POST owner with a JSON body ×1; 8 workers; 30 s warm-up; 60 s window; 3 repetitions each with an idle baseline; RAPL `package-0`). Started through the API, as the UI does:
- all 6 runs valid; 360,900 requests, 0 errors;
- 1800 / 1962 / 2252 req/s, p50 about 2.8 ms;
- idle 2.02 W, loaded 6.46 W;
- **net energy per request 2.22 ± 0.18 mJ** (2.20 / 2.05 / 2.41), consistent with the earlier hand-run 2.38 mJ.
A 1-repetition smoke series ran first. The manifest page was checked in headless Chrome.

Checks:
- Rails 235 (8 new in `series_test.rb`: plan order and seed, validator rules, acquisition, load spec load/idle/forbidden, warm-up gate, the series end to end with net figures and export, a run whose agents die frees its channel, one active series, agent unavailable, cancel); RuboCop and Packwerk clean.
- cargo 41 (JSON reader, spec parsing, mix with POST body/headers/weights, spec-driven idle loop, refused spec); fmt and clippy `-D warnings` clean (MSRV 1.74).
- UI: tsc, vitest 38 (loadStats; baselines kept out of energy stats), build, lint at baseline.
- Schemas: contract 11/11 and examples 8/8.

## Load test form (UI, issue #26) — on `feature/26-mb-load-test-form`

Endpoints and payloads are now defined in a form instead of raw JSON.
- **Plan page:** the method "HTTP load test (coordinated)" opens `LoadTestForm`:
  1. **Service under test:** base URL, service id, load generator id.
  2. **Request mix:** one row per endpoint with name, method (themed Select), path (prefixed by the base URL), weight and share %, an expandable **JSON body** editor (live validation, Format, Clear), **headers** (key/value rows), reorder, and remove.
  3. **Load and measurement:** concurrency, timeout, warm-up, window, cooldown, repetitions, baseline, order, and the measuring channel (an energy instrument is preferred over a utilization estimate).

  The model is `loadTest.ts` (draft ↔ manifest, `validateDraft`, which mirrors the server's rules). The manifest JSON is generated (a read-only preview), and Submit stays disabled while any field is invalid. Edit and Duplicate on a load-test manifest reopen it in the form.
- **Manifest page:** a **Workload** card shows the service, concurrency, timing, series size, measuring channel, and the request mix (method, path, weight, share, headers, expandable body).
- The old JSON-only template (`buildHttpLoadManifest`) is removed.

Checks: UI tsc, vitest 45 (7 new: draft round-trip, normalization, validation, form add/edit/body-error/remove), build, lint at baseline. Checked in headless Chrome: the form, a POST body with an invalid-JSON error (Submit disabled), and the manifest page's Workload card.

## Fixed rate, per-request energy, request ranking, and A/B comparison (issue #26) — on `feature/26-mb-fixed-rate-profile-compare`

1. **Fixed request rate:** `http_load` **1.2.0** adds `rate_rps`.
   - The agent schedules requests at that total rate (open loop): worker *w* takes every *n*-th slot of one schedule, so the mix and the rate are exact, and `concurrency` caps the requests in flight.
   - Latency is measured from the scheduled time, so queueing is not hidden, and requests sent more than 10 ms behind schedule are counted as `late`.
   - The summary reports `mode`, `rate_rps`, and `late` overall and per request.
2. **Per-request profile:** `method.profile: per_request`.
   - A series runs each request of the mix on its own: one loaded run per request per repetition, all linked to that repetition's idle baseline, with the order rotating between repetitions.
   - New run column `request_index`; the load spec sends a profile run only its request.
   - `RunMetrics` and the runs API and CSV carry `request_index` and `request_name`. Each request type's net energy per request is **measured**, not apportioned from a mix.
3. **Request ranking** (manifest page): a view switcher ranks request types by net energy per request (with 95% CI and the cost relative to the cheapest), latency p95, p50, or p99, throughput, error rate, or late requests, worst first, with a green → red heat bar.
4. **A/B comparison** (`/projects/:id/compare?a=&b=`, the **Compare…** button):
   - per metric: mean ± SD (n) for each side, and B − A with its 95% CI and p-value (Welch's t-test; Student-t implemented in `stats.ts`);
   - a verdict only when the CI excludes zero, and a headline sentence;
   - a per-request comparison when both are profiles, and warnings when the setups differ.
   Every metric uses the same sample: loaded runs with a **valid** result. A partial run is now also excluded from the latency and throughput summaries.
5. **Form:** the load model (fixed rate or closed loop), the rate, and what to measure (the whole mix or each request separately).

**Verified live (PetClinic, RAPL):**
- **Per-request profile** (500 req/s, 30 s windows, 3 repetitions; 18 runs, all valid; 75,000 requests per type, 0 errors): list vets 4.31 ± 1.45 mJ, add owner 4.19 ± 0.68, list pet types 3.75 ± 1.60, get owner 3.54 ± 1.59, list specialties 3.35 ± 1.69 (95% CI). The intervals overlap, so the types cannot be told apart at n = 3 on this whole-package setup.
- **A/B, G1 vs SerialGC** (fixed 1000 req/s): **inconclusive**. On each side the first loaded run, right after a container restart (cold JVM), fell behind (about 39,900 of 40,000 late), was correctly marked `partial`, and is excluded. That leaves n = 2 per side; net energy per request is 4.35 vs 3.67 mJ, with a CI that includes zero.
- **Follow-up:** a series-level warm-up (or a longer `warmup_s`) for a freshly started service.

Checks:
- Rails 239 (4 new: profile plan and rotation, profile load spec with rate, profile validation, profile series with per-request net figures), RuboCop and Packwerk clean.
- cargo 43 (2 new fixed-rate tests; the schedule-count assertion is exact and lateness is not asserted, so the test holds under CPU contention), fmt and clippy clean.
- UI: vitest 56 (t-table values, Welch, ranking views and heat, compare verdicts, valid-only samples), build, lint at baseline.
- Schemas: contract 12/12.

## Series warm-up (prime run) and 5-repetition reruns (issue #26) — on `feature/26-mb-series-prime-run`

- **`method.series_warmup_s`:**
  - a series starts with a **prime run** (condition `prime`, repetition 0) that applies the whole mix at the same load for that long, so a freshly started service is warm (JIT, caches) before anything is measured;
  - the run is recorded with its evidence but **excluded from every statistic and comparison**, and shown as P in the series card and as a "Prime" pill;
  - its load spec has no extra warm-up and lasts `series_warmup_s`;
  - collector acquisition, the agent launcher deadline, and the watchdog are run-aware (`ManifestSpec.acquisition_s(manifest, run:)`);
  - the migration allows the `prime` condition, and the form has a "Series warm-up (s)" field (default 60).
- **Verified live:** every series started from a freshly restarted PetClinic container. Each prime run absorbed the cold JVM (all requests late, p50 15–43 s), and **every measured run after it was valid** (0 of 61 partial), at the exact fixed rate with almost no late requests.
- **Per-request profile, n = 5** (500 req/s, 30 s; 31 runs):

  | Request | Net energy / request (95% CI) |
  | --- | --- |
  | list vets | 4.59 ± 1.66 mJ (one outlier run at 6.95) |
  | add owner | 3.74 ± 0.19 |
  | get owner | 3.66 ± 0.19 |
  | list specialties | 3.25 ± 0.23 |
  | list pet types | 3.18 ± 0.20 |

  **add owner and get owner cost measurably more** than list pet types or specialties: +0.5 mJ per request, with the 95% CI excluding zero.
- **G1 vs SerialGC, n = 5** (1000 req/s, 40 s): 6.091 vs 6.032 mJ per request, B − A −0.059 mJ (−1.0%), 95% CI −0.296 to +0.177, so **no difference**; latency and power are equal too. With the cold runs gone, the spread fell from about 1 mJ to about 0.15 mJ.
- **Follow-up (done in the next change):** the ranking marked "Worst" by mean even when its CI overlapped the others (list vets).

Checks: Rails 240 (1 new: prime plan, acquisition, load spec), RuboCop and Packwerk clean; cargo 43; UI tsc, vitest 57 (prime excluded from comparison; series warm-up round-trip), build, lint at baseline; schemas 12/12.

## Request ranking: Worst and Best only when significant (issue #26) — on `feature/26-mb-ranking-significance`

- The request ranking marks **Worst** or **Best** only when that request is clearly separated from **every** other one: the 95% CI of each difference excludes zero (Welch's t-test on per-run values, in the view's bad direction).
- Otherwise the top row says "highest mean · overlaps others". The heat colours still follow the means, and a footnote explains the rule.
- `requestEnergy` now keeps per-run values for every view (p50/p95/p99, throughput, error %, late %), so the rule applies in all views, not only energy.
- **On the PetClinic n = 5 profile:** list vets (4.59 ± 1.66 mJ, one outlier) is no longer called Worst; no request is called Best, because list pet types and list specialties overlap.

Checks: UI tsc, vitest 59 (clear separation gives badges; overlapping intervals give none; badges also in the throughput view), build, lint at baseline. Checked in headless Chrome on the real profile.

## Ranking: median view and outlier runs; 120 s series warm-up default (issue #26) — on `feature/26-mb-ranking-median-outliers`

- **Mean / Median switch** on the request ranking. The median ranks without letting one spiked run pull the order. The other statistic is shown under the ranked one; Worst and Best (a test of means) appear in the mean view only; the Relative column follows the selected statistic.
- **Outlier runs** are flagged per request: a run more than 3 robust SDs (1.4826 × MAD) from that request's median, given at least 4 runs and MAD > 0. A "1 outlier run" pill gives the value in its tooltip (`median`, `outlierIndices` in `stats.ts`).
- **Series warm-up default 120 s** in the load-test form (was 60 s): on TeaStore and Shopizer, the first repetition after a 60 s prime still ran high.
- **Quiet reruns (other Java apps, Green Arch project; see the series plans there).** Gated on package power < 2.0 W for 2 minutes, with browsers closed (the QEMU VM is Docker Desktop's and stays). Idle baselines were ±0.03–0.05 W, against ±0.3–1.0 W with browsers open; all 73 runs valid, 0 errors.
  - **TeaStore** (30 req/s, n = 5): about 53.7 ± 6.9 mJ > product 33.9 ± 11.0 > home 12.0 / login 10.9 (significant). Category listing has a median of 21.4 with one 140 mJ outlier.
  - **Shopizer reads** (100 req/s): products in category 13.8 ± 1.1 > product detail 9.0 ± 1.0 > store info 7.5 ± 1.5 (significant).
  - **Shopizer cart creation** (10 req/s): 48 ± 32 mJ, median 36.

Checks: UI tsc, vitest 63 (median and MAD outliers on the TeaStore case; ranking median view; 120 s default), build, lint at baseline. Checked in headless Chrome on the TeaStore quiet-rerun profile (mean and median views).

## Runs lists: server-side pagination, filtering, and sorting (issue #40) — on `feature/40-mb-runs-server-pagination-sort`

- **`RunsQuery`:** filters, sorts, and pages runs in SQL. Lateral joins bring in each run's latest result, latest attempt, load summary, and paired baseline result.
  - Filters: state, condition, attempt, outcome (or none), measurement class, request, and started from/to (ISO; to is exclusive).
  - Sorts: started, repetition, state, outcome, gross energy, power, req/s, p95, net energy per request (the same formula as `RunMetrics`), and manifest revision. Missing values sort last.
  - The response adds `total_pages`, `unfiltered_total`, `sort`, and `dir`; the default is newest first, and a page past the end clamps to the last.
- **API:** `GET /manifests/:id/runs` uses it, and the new `GET /plans/:id/runs` lists every run of a plan's manifests (with the revision).
- **UI** (`RunsTable` + `Pagination`): the table fetches one page at a time. Sortable column headers (`aria-sort`, ▲▼) and every filter go to the server, with "Showing 26–50 of 312 runs (filtered from 400)", page buttons, and 25/50/100 per page. It ignores stale responses and dims the table while loading.
- **Plan page:** no longer loads every manifest's runs to merge them in the browser.
- **Manifest statistics and Compare:** `api.runs` now fetches all pages, fixing a silent cap at 100 runs.

Checks: Rails 244 (4 new in `runs_pagination_test.rb`: paging and clamping, derived sorts matching `RunMetrics`, server filters, plan-wide list), RuboCop and Packwerk clean; UI tsc, vitest 67 (4 new: paging, sort toggle, filters, page size; the filter-to-query mapping), build, lint at baseline. Checked in headless Chrome: the PetClinic profile sorted by net/req, and page 2.

## Wide-screen layout; misleading energy means fixed (UI, issue #40) — on `feature/40-mb-wide-screen-layout`

- **Wide screens:**
  - data pages use up to 1760 px (was 1100 px; about 60% of a 2000 px monitor stayed empty), while form pages (Account, Settings, Members) keep the readable 1100 px (`.page.narrow`);
  - on the manifest page, Summary and Series sit side by side, then Workload and Load test, in a `.dash-grid` that is two columns at ≥ 1500 px, with an odd last section spanning the row; the ranking and runs tables stay full width;
  - the page header wraps the title rather than the action buttons (`.btn` no longer wraps).
- **Misleading means fixed:**
  - the manifest Summary said "no valid runs yet" for a per-request profile with every run valid; it now says "per request type: see the ranking";
  - the plan page's manifest card averaged gross energy over **every** valid run, including idle baselines, warm-up (prime) runs, and different request types (e.g. "75.3 ± 39.8 J" on the Shopizer profile). `PlanActivity` now averages loaded whole-mix runs only and flags `per_request`, and the card then says "Energy per request type · see the ranking".

Checks: Rails 245 (1 new: the manifest mean excludes baselines, prime runs, and profile runs), RuboCop clean; UI tsc, vitest 67, build, lint at baseline. Checked in headless Chrome at 2000 px (manifest, plan, and run pages) and at 1280 px (unchanged single column).

## Always-on device agents, device inventory, Pi 5 PMIC and PowerJoular sources (issue #35, first slice) — on `feature/35-mb-device-agent`

- **Device tokens.**
  - **Model:** `Resources::HostToken` (`vfdev_…`) is bound to one host and valid until revoked. Only its SHA-256 digest is stored, and the secret is shown once.
  - **API:** lab operators create and revoke tokens (`POST`/`DELETE /registry/hosts/:slug/tokens`).
  - **Scope:** this is the bearer-token step before mTLS; the rest of #35 (one-use enrollment, mTLS, renewal) is still open.
- **Always-on agent.** `vf-agent --daemon` (`src/daemon.rs`) runs under systemd (`packaging/vf-agent.service`).
  - **Heartbeat:** every 10 s it calls `POST /api/agent/device/heartbeat`. The host shows online while its last heartbeat is under 35 s old.
  - **Assignments:** at run start, `RunStarter` queues a role on an enrolled host as a `Resources::AgentAssignment` instead of issuing a grant. The heartbeat claims it and issues the grant at that moment, so no grant secret is ever stored. An assignment for a concluded attempt or a fenced lease expires.
  - **Roles:** the daemon starts each role as a child `vf-agent`, as the local launcher does. `AgentLauncher` waits for remote participants to conclude the attempt, and the series job expires unclaimed assignments.
- **Inventory.**
  - **Contents:** `src/inventory.rs` covers OS, kernel, arch, board, CPU (model, cores, max/min MHz, governor), memory, firmware and throttling, and Python, Java, and Docker versions. It is stored on the host (`inventory`, `inventory_at`) for research provenance.
  - **Detected sources:** `pi5_pmic`, `powerjoular`, `codecarbon`, `rapl`, `utilization_tdp`, each with available or not and a detail.
  - **When it is sent:** on start, hourly, and on **Refresh** (`POST /registry/hosts/:slug/refresh`), but never while a role runs, so it cannot disturb a measurement.
- **Choosing the instrument.**
  - **Add as instrument:** this button on a detected source (`POST /registry/hosts/:slug/sources/:kind`, `Resources::SourceCatalog`) commissions `reg:instrument/<host>-<kind>` with one available channel. The channel's capability matches what the collector source declares.
  - **Measure with:** the load-test form's picker lists it, with the agent's online or offline status.
- **Collector sources.**
  - **`pi5_pmic`:** sums V × A over the PMIC rails at up to 10 Hz; `hardware_measured`, `dc_rail`, uncalibrated. Every rail is kept as native evidence.
  - **`powerjoular`:** read from PowerJoular's per-second CSV; `software_estimated`, `other`.
  - **Schemas:** plugin schemas `instrument.pi5_pmic-1.0.0` and `instrument.powerjoular-1.0.0`.
- **Devices redesign** (second commit).
  - **List:** the Devices page lists machines in a table or as cards (the choice is remembered). Machines are paginated (10, 25, or 50 per page), searchable by name, board, OS, or IP, and filtered by in service, online, offline, decommissioned, or all. The list polls every 10 s.
  - **Add machine:** one dialog creates the host and its first token (`POST /registry/hosts` with `issue_token`), shows the token once, and gives the install steps. A new machine is `planned` until its agent connects, then `available`.
  - **Machine page** (`/devices/:slug`, `GET /registry/hosts/:slug`):
    - status, agent, running roles, available channels, and when details were last reported;
    - the full system inventory and the detected sources;
    - an instruments table, with each instrument marked added automatically or by hand, plus its state and channel transitions;
    - an **Add an instrument by hand** form (instrument with a driver such as INA260, then a channel with its capability);
    - agent tokens;
    - **Decommission** (`POST /registry/hosts/:slug/decommission`), which revokes tokens, expires unclaimed roles, and retires the machine, its instruments, and its channels. It is refused while a run holds a channel; run history is kept.
  - **Automatic instruments:** when an inventory arrives, `SourceCatalog.sync!` adds each detected source as an instrument. A source that is no longer detected goes to maintenance and comes back when detected again; a quarantined or retired channel is left alone. **Add as instrument** is no longer needed.
- **Devices page (first commit, replaced by the redesign).** A **Machines** section showed one card per host:
  - online, offline, or no agent, with the last heartbeat, IP, version, and running roles;
  - the inventory summary and **Refresh**;
  - measurement sources with **Add as instrument**;
  - tokens with create (shown once, with the install steps) and revoke.

  It polls every 10 s.
- **Tooling.**
  - `apps/agent/scripts/sync_to_device.sh` copies the agent, collector, and analysis package to a device.
  - `packaging/install-device-agent.sh` installs the service. It asks for the token, writes `/etc/verdeflow/vf-agent.env` (mode 600), and adds the user to `video` for `vcgencmd`.
  - `scripts/remote_check.sh` is a one-off connection check with a single grant.
  - `vf-agent` refuses `--attempt` without a grant instead of silently running the demo.

Checks:
- **Rails:** 251 tests pass, including 7 in `device_agent_test.rb`: token issue/refuse, heartbeat and inventory, refresh, revocation, claim-time grants, expired assignments, and adding a detected source. RuboCop and Packwerk are clean.
- **Agent:** 50 tests pass (inventory fixture for a Pi 5, reply parsing, role arguments, heartbeat body); clippy and fmt are clean.
- **Collector:** 87 tests pass (PMIC parsing and sum, PowerJoular CSV).
- **UI:** tsc, vitest 73 (6 new), build, and lint at baseline pass.
- **End to end on this laptop:** the daemon came online, stored its inventory, claimed target and collector roles, measured RAPL, and the attempt succeeded with a valid result. The Devices page was checked in headless Chrome.
- **Redesign checks:** Rails tests in `device_agent_test.rb` now number 11 (4 new: add with token, then into service when the agent connects; automatic instruments following detection; decommission; refused while in use). UI vitest 77 (7 new in `DevicesPage.test.tsx`: helpers, paginated table and the cards toggle, decommissioned machines hidden, add dialog with the one-time token, invalid name, machine page, decommission confirm). Checked in headless Chrome with a live agent: list, cards, add dialog, machine page (CodeCarbon and psutil instruments created automatically), and decommission, after which the agent logged "device token refused".
- **Not yet run on the Pi.**

## Failure reasons on the run page; PowerJoular that cannot run is detected (issue #35) — on `feature/35-mb-agent-error-detail`

- **Failure reasons:** a participant that fails now reports why with `fail` (`{"error": …}`, at most 600 characters, e.g. the collector's measurement error). `Coordination#summary` returns it per participant, and the run page shows it under the participant's row, not only in the device's journal.
- **PowerJoular detection:** the agent runs `powerjoular -h` and checks the output for loader errors (missing glibc version or shared library, wrong CPU). A PowerJoular that cannot start is reported as *installed but cannot run: <error>* and not available, so `SourceCatalog.sync!` puts its instrument in maintenance and the load-test form stops offering it.
  - **Found on the first real Pi** (`datasling-pi`, Raspberry Pi OS Bookworm, glibc 2.36): `/usr/bin/powerjoular` needs GLIBC_2.38. `apps/agent/packaging/README.md` explains how to build PowerJoular on the Pi.
  - **The Pi 5 PMIC works on that Pi:** a 10 s idle check gave a valid hardware_measured result of about 2.83 W.

Checks: Rails 256 (1 new: the failure reason in the summary), RuboCop clean; agent 52 (2 new: a bounded error detail, an unrunnable PowerJoular), clippy and fmt clean; UI tsc, vitest 77, build, lint at baseline.

## Pi run checks: throttling, quiet start, storage and frequency cap (issue #35) — on `feature/35-mb-pi-run-checks`

Three checks that keep runs on a Raspberry Pi comparable:

- **Throttling per run.** `measure.py` reads `vcgencmd get_throttled` just before and just after acquisition on any host that has `vcgencmd` (`host_checks.py`). Any of these makes the acquisition partial (flag `throttled`):
  - under-voltage, frequency capping, throttling, or the soft temperature limit at either end;
  - one that newly occurred between the two readings.

  The analysis then caps the result at partial, so it is not averaged into energy statistics. The readings and reasons are kept in the native evidence.
- **Quiet start.**
  - **Agent side:** before the collector reports `start`, it runs `python -m verdeflow_collector.quiet`. This waits until the host's power has settled: two consecutive 2 s means within 3%, and at most `max_w` if set. It reads the Pi 5 PMIC, or power derived from RAPL. The limit is 45 s.
  - **Recording:** the wait's record goes into the measurement spec as `quiet_wait`. A run on a host that never settled is partial (flag `not_quiet`). The other participants already wait for the collector's start.
  - **Configuration:** on by default for `pi5_pmic` and `rapl`. The `pi5_pmic` 1.0.0 config gains an optional `quiet` setting (boolean or `{max_wait_s, settle_pct, max_w}`).
  - **Run page:** shows a **Disturbed** card (Throttled, Host not quiet), and the result JSON carries `acquisition_flags`.
- **Device details.**
  - **Storage:** the inventory reports the root device and filesystem, the kind (NVMe, SD card or eMMC, USB or SATA), the disk model, and the size.
  - **CPU:** it adds `scaling_max_mhz` and `scaling_min_mhz` (the cap in force) and the Pi firmware's `arm_freq`.
  - **Machine page:** shows the storage, and "capped at N MHz" when a cap is set.

Checks:
- **Collector:** 96 tests pass (9 new in `test_host_checks.py`: throttle bits, a settled or unsettled wait with a fake clock, the power ceiling, a throttled run partial with its readings kept, a run on an unsettled host partial).
- **Agent:** 55 tests pass (quiet record merged into the spec; storage and cap; partition to disk); clippy and fmt are clean.
- **Rails:** 256 tests pass; RuboCop is clean.
- **UI:** tsc, vitest 77, build, and lint at baseline pass.
- **Schema contract:** 12/12.
- **Live on this laptop:** the quiet wait on RAPL settled after 14 s at 2.68 W.
- **Not yet run on the Pi:** sync the agent and collector to it.

## Deploying the software under test from project images (issues #65, #35) — on `feature/65-mb-image-deployments`

- **Registry logins and images per project.**
  - **Logins:** `Experiments::RegistryCredential` holds a registry, a username, and a token. The token is encrypted with Active Record encryption (keys in Rails credentials), write-only in the API, and only maintainers and system admins manage logins.
  - **Images:** `Experiments::ContainerImage` holds a repository and an optional login for the same registry. A new **Images** page under each project lists both.
  - **Registry client:** `RegistryClient` lists tags and resolves a tag to its digest with the registries' bearer-token flow (GitHub Container Registry, Docker Hub). Live check: Docker Hub resolved `postgres:16`.
- **Manifests pin their images.** The `target` block gains `repository`, `tag`, and `dependencies[]` (each with an optional `added_latency_ms`). These are additive schema changes, and the contract still passes 12/12. On create or update, `TargetPinning` resolves tags to digests with the project's login, or refuses with `image_not_resolved`.
- **Deployments.**
  - **Spec:** `DeploymentSpec` builds a compose document (app, dependencies, `tc netem` latency helper, limits) and the readiness probe. It stores only credential ids.
  - **Queueing and waiting:** `DeploymentRunner` queues an `Experiments::Deployment` for the target machine and waits until it is ready, failed, or past 20 minutes.
  - **Hand-over:** the device heartbeat hands pending deployments over with the logins' tokens at claim time. The agent reports progress at `POST /api/agent/device/deployments/:id`.
  - **Series:** `SeriesExecutionJob` deploys before the first run, and the series fails with the reason if the deployment fails.
  - **Manifest page:** **Deploy now** and the deployment history (`/manifests/:id/deployments`).
- **Agent** (`src/deploy.rs`, on its own thread so heartbeats continue).
  - **Steps:** write `compose.json` → `docker --config <throwaway> [--host <current endpoint>] login --password-stdin` → `compose pull` → delete the config → `compose up -d --remove-orphans` → HTTP or TCP readiness probe → report with container states, or with the failure reason and a log tail.
  - **Context fix:** the throwaway config would drop the user's docker context (found live with Docker Desktop), so the agent passes the current endpoint explicitly.
  - **Installer:** it now adds the user to the `docker` group.
- **UI.**
  - **Load-test form:** a **Deploy the service with VerdeFlow** section: machine (with IP and status), image, tag with suggestions from the registry, port, readiness path, environment, database image, tag, host name, environment, and added latency.
  - **Manifest page:** a **Deployment** card shows the pinned images, the latency badge, the latest deployments with errors and logs, and **Deploy now**.

Checks: Rails 272 (16 new: `registry_client_test`, `container_images_test`, `deployments_test`), RuboCop and Packwerk clean; agent 60 (5 new for deploy), clippy and fmt clean; UI tsc, vitest 86 (9 new), build, lint 13 (one more of the existing data-loading pattern); schema contract 12/12. **Live on this laptop:**
- **Deployed:** a `traefik/whoami` + `redis:7-alpine` stack, pinned by digest, deployed through the daemon and ready in 78–86 s.
- **Latency:** `tc netem delay 1ms` on the dependency measured a round trip of 1.15 ms minimum.
- **First attempt:** failed on the docker context, which was then fixed.

Not yet run on the Pi; the PetClinic image is not in ghcr.io yet.

## Fix: a local load generator could start before a device agent's roles (issue #35) — on `fix/26-mb-prime-acquisition`

- **Found:** the first PetClinic dry run on the Raspberry Pi (5 Dec, over a phone hotspot). In the series' warm-up (prime) run, the load generator on the laptop started its load at 13:35:11.8. The Pi's target and collector only acknowledged at 13:35:14.5 and started measuring at 13:35:32.0 (after the claim and the quiet-start wait). So 20 s of load went unmeasured, and coverage was 83%.
- **Cause:** `Coordination#participants` listed only the roles with an issued grant. A role queued for a device agent gets its grant only when the device claims it on a heartbeat, so the load generator looked like the only participant and was let through. The loaded runs escaped only because their 15 s warm-up outlasted the claim; the prime run has no warm-up.
- **Fix:** roles queued for a device agent (assignments `pending` or `claimed`) count as participants from the start. The load generator is then told `participants_not_ready` until they have acknowledged, and waits for the collector's acquisition as before.
- **Regression test:** it fails without the fix.

Dry-run results with this setup (PetClinic, one repetition, 20 req/s, PMIC). The setup worked end to end:
- **Deployment:** deployed by the agent in 193 s.
- **Baseline:** 2.62 W.
- **Net energy per request:** d0 eager N+1 ≈ 36.7 mJ, d2 batch ≈ 15.3 mJ, d1 join fetch ≈ 11.9 mJ, d3 projection ≈ 11.4 mJ.
- **Latency:** p50 is about 40 ms for every design (the hotspot), so latency is not meaningful until the wired network is in place.

Checks: Rails tests pass (1 new), and RuboCop is clean.

## Figure export and branded PDF reports (issue #40) — on `feature/40-mb-report-exports`

Lets results be reused in other documents. Branched from `fix/26-mb-prime-acquisition` (not yet pushed), so it carries that fix.

- **Request ranking as an image.** The manifest page's request ranking card has a **Download** menu: SVG or PNG (2×, white background), each with or without a "Measured with VerdeFlow" credit. The figure (`apps/ui/src/rankingExport.ts`) has a title (plan · manifest), a subtitle (instrument, fixed rate, window, runs per request), bars coloured best to worst, 95% CI whiskers in the energy view, method and path, the value, latency and throughput, Worst/Best badges, and a caption. The values are the card's current view.
- **PDF reports.** `GET /api/projects/:pid/manifests/:id/report` and `GET /api/projects/:pid/plans/:plan_id/report` (`experiments:read`, a 404 when refused, audited as `report:download`) return A4 PDFs. Each carries the VerdeFlow logo and green in the header and "Generated by VerdeFlow · time · Page x of y" in the footer. The manifest report covers setup (workload, requests, instrument and channel, pinned image digests and dependencies, the machine's last-reported inventory), results (counts, outcomes, idle baseline, and for a per-request profile a vector ranking chart and table), every run, and notes. The plan report starts with an overview of every manifest (with each one's highest and lowest request) and then a section per manifest with runs. Both pages have a **Download PDF** button.
- **Server-side statistics.** `RankingStats` is a line-by-line Ruby port of `apps/ui/src/stats.ts`: t-distribution, CI95, Welch, median, MAD outliers. Its tests use the UI's reference values. `RequestRanking` builds the per-request rows from `RunMetrics`, as the page does.
- **Dependencies.** Prawn 2.5 and prawn-table, with pdf-reader for tests only. DejaVu Sans, Sans Bold and Sans Mono (with Bold) are vendored in `apps/control_plane/vendor/fonts/` with their license, so ±, −, · and × render.
- **Checks.**
  - Rails: 280 runs, 0 failures; rubocop and packwerk are clean.
  - UI: tsc passes; vitest 92/92; lint at the 13-warning baseline; the build passes.
  - Both buttons were clicked in headless Chrome against the dry-run data: a 3-page manifest report and a 6-page plan report.
- **Running the server.** A running Rails server must be restarted to load Prawn after `bundle install`.

## Fix: each deployment starts from a clean stack (issue #65) — on `fix/65-mb-clean-deployments`

Branched from `feature/40-mb-report-exports`; neither is pushed yet.

- **Symptom:** the first PetClinic deployment after the 5 Dec series failed with "not ready after 300 s".
- **Cause:** `docker compose up` reused the `verdeflow` project's existing containers and Postgres's anonymous data volume. The database was already seeded, so PetClinic's own seeding hit `duplicate key … (username)=(admin)` and the app stopped before opening its port.
- **Fix:** `vf-agent` (`deploy.rs`) now runs `docker compose down --volumes --remove-orphans` before `up`. Every deployment starts from a fresh database, which also keeps series comparable.
- **Checks:** cargo clippy is clean (`-D warnings`); all cargo tests pass, and the deploy test asserts the `down` before the `up`.
- **On the device:** rebuild and reinstall the agent there (see `apps/agent/scripts/sync_to_device.sh`). Until then, run `docker compose -p verdeflow down -v` on the device before a series.
- **Network:** the laptop and Pi now talk over a direct cable (laptop `10.42.0.1`, Pi `10.42.0.2`; Wi-Fi only for internet and image pulls). The API listens on `127.0.0.1` and `10.42.0.1`.

## Compare page for per-request manifests (issue #26) — on `fix/65-mb-clean-deployments`

- **Hides the empty summary table.** When neither manifest has whole-mix runs (per-request profiles), the page no longer shows the empty metric table with its "Needs 2+ runs each" verdicts and banner.
- **New headline.** It leads with a per-request headline (`requestHeadline` in `compare.ts`) naming the request types whose 95% interval of B − A excludes zero.
- **Target address in Setup.** The table gains a "Load sent to" row (the target URL), shown but not counted as a mismatch. It shows, for example, hotspot against cable.
- **Checks:** UI tsc passes; vitest 94/94; lint at the 13-warning baseline; the build passes.

## Neutral sample names (no issue)

A UI test fixture's project name and one status heading now use neutral wording. Checks: UI vitest passes.

## One-step device agent update (issue #35) — on `feature/35-mb-agent-update-script`

- **`apps/agent/scripts/update_device.sh <user>@<device>`** (run on the control-plane machine): syncs the sources (`sync_to_device.sh`), then over `ssh -t` runs `packaging/update-installed-agent.sh` on the device.
- **`packaging/update-installed-agent.sh`** (on the device):
  - builds the release binary (it sources `~/.cargo/env` for a rustup install);
  - exits without a restart if the binary is unchanged;
  - refuses to restart while the agent has child processes, i.e. a run is in progress (exit 3; `--force` overrides);
  - otherwise installs to `/usr/local/bin`, restarts `vf-agent`, waits for it to be active, and prints the last log lines.
- **Version marker:** the synced commit (with `+local-changes` when uncommitted) goes to `~/verdeflow/.synced-commit`, which is git-ignored.
- **Checks:** `bash -n`; the four device-side cases (new idle, unchanged, busy, busy with `--force`) were run against stand-in `systemctl`, `sudo` and `pgrep` with a real `cargo build`. Not yet run against the Pi.

## Series queue (issue #26) — on `feature/26-mb-series-queue`

Several manifests' series can be queued to run one after another, unattended.

- **Starting a queued series:** `POST …/manifests/:id/series` with `queue: true` creates the series in the new state `queued`.
- **How the queue advances:** `SeriesQueue.advance!` starts the oldest queued series once no series is `pending` or `running`. A transaction-level advisory lock makes sure it starts at most one. It is called:
  - when a series is queued;
  - when any series ends (`SeriesExecutionJob`'s `ensure`: finished, failed or cancelled);
  - every minute by `SeriesQueueJob` (`config/recurring.yml`), so a restart or a crashed job cannot stall the queue.
- **One per manifest:** a manifest has at most one queued, pending or running series. The migration widens `series_state_valid` and the partial unique index `index_series_one_active_per_manifest`.
- **Queue status:** `GET …/series/queue` lists the project's running and queued series with their manifest and plan.
- **Cancelling:** cancelling a queued series removes it from the queue at once.
- **UI:**
  - **Manifest page:** **Add to queue** next to **Run series**. A queued series shows its place, and its Cancel becomes **Remove from queue**.
  - **Project page:** a **Series queue** card, refreshed every 10 s, lists the running and queued series in order.
- **Checks:**
  - Rails: 284 tests (4 new); RuboCop and Packwerk clean.
  - UI: tsc passes; vitest 96 (2 new); lint at the 13-warning baseline; the build passes.

## Host activity recorded with each measurement (issue #35) — on `feature/35-mb-host-activity`

- **What:** the collector (`verdeflow_collector.host_activity`) takes a snapshot just before and just after acquisition and stores the differences in the run's native evidence as `raw.host_activity`. It records:
  - **per container** of the deployed compose project (`verdeflow`, override with `VERDEFLOW_COMPOSE_PROJECT`): CPU time from the cgroup v2 `cpu.stat` (usage, user, system µs), and voluntary and involuntary context switches summed over the container's threads (approximate for threads that start or exit mid-window);
  - **host:** `/proc/stat` CPU ticks by mode with a derived busy share, total context switches and interrupts;
  - **CPU idle states:** `cpuidle` time and entries per state summed over CPUs, with the share of the window.
- **Finding the cgroup:** the usual systemd or cgroupfs path, or else the main process's `/proc/<pid>/cgroup`. Containers whose cgroup is not visible (e.g. Docker Desktop's VM) are skipped.
- **Never affects the outcome:** activity is recorded, never judged. A failed read never fails the measurement.
- **Native formats unchanged:** it is added only where the host checks already wrap the native readings, i.e. every run on a Raspberry Pi. Other sources' native formats are unchanged, so it is not yet recorded on other hosts.
- **Purpose:** to separate work (CPU time per request) from waiting, e.g. why added database latency changes the N+1 design's energy per request.
- **Checks:**
  - collector: 102 tests (6 new: a fixture host with two snapshots, missing data, the Pi evidence, the unchanged native format elsewhere, a read failure, the cgroup found via the process);
  - analysis 24, orchestrator 10, schema contract 12/12, examples 8/8;
  - a live smoke test of host and idle-state readings on Linux.
- **Not yet done:** run views, CSV columns, and a smoke test against a real container cgroup (only possible on the Pi).

## Series names and labels; filters that also drive summaries (issue #26) — on `feature/26-mb-series-names-labels`

- **Naming series.** A series has a human-friendly `name` ("Series N", its place among the manifest's series, unless given) and an optional `label`, a short lowercase tag (1–40 of a–z, 0–9, `.`, `_`, `-`; spaces become `-`).
  - **Setting them:** both can be set when a series is started or queued (`POST …/series` with `name`, `label`) and changed later with `PATCH /projects/:pid/series/:id` (audited `series:update`).
  - **Migration:** adds the columns with check constraints and a label index, and backfills existing series as "Series N".
- **Filters.** `RunsQuery` filters by `series` (public id) and `series_label`.
  - **Page response:** carries `series_options` (every series of the unfiltered runs) and `outcome_counts` (of the filtered runs). Each run carries `series_name` and `series_label`.
  - **Reports:** take the same filters (`RunsQuery#run_ids`) and state the active filter under the title. The runs table in the PDF gains a Series column.
  - **Export:** `runs.csv` gains `series_name` and `series_label`.
- **UI:**
  - **Runs table:** Series and Label menus, and a Series column. The table can take its filters from the page (`filters`, `onFiltersChange`, `onPage`).
  - **Manifest page:** owns the filters, so the summary, load statistics, request ranking (and its figure export, whose subtitle names the filter) and the PDF use exactly the filtered runs, with a banner saying so.
  - **Plan page:** its Runs, Valid results and Valid rate figures follow the filter (server-side outcome counts), and so does its PDF.
  - **Series card:** name and label fields for the next series; the latest series' name and tag with **Rename**; and an "Earlier series" list, each with Rename.
  - **Compare page:** an optional series or label per side (in the URL, `aRuns` / `bRuns`). It no longer prompts for loaded runs when neither side has any.
  - **Series queue card:** shows names and labels.
- **Checks:**
  - Rails: 288 tests (4 new: default names and normalisation, naming at start and rename/relabel with invalid labels refused, filtering by label and series with options and counts, the filtered PDF and the export columns); RuboCop and Packwerk clean.
  - UI: tsc passes; vitest 99 (3 new for the filter helpers, plus queue-card names); lint at the 13-warning baseline; the build passes.
  - Live: on the "Pi idle" manifest, labelling the two series `desktop` and `headless` and filtering gives the headless summary (2.70 W, CV 0.3%). Comparing label against label on the compare page reproduces −0.25 W (−8.4%, p < 0.001).

## Next work

1. The external power meter epic #86: finish #34 by running `doc/protocol/INA260_QUALIFICATION.md` on the Pi with a reference instrument (the code is in); then #13/#36 cross-host coordination and #14, the first Pi DC measurement. It also carries the project `lab_operator` actions (`Access::Policy#operate_lab?`) moved from #91. Follow-ups: the generator participant over the same `/api/agent/...` surface; mTLS enrollment (#35) to bind machine identity to a certificate; an S3/MinIO evidence backend and Parquet samples (#10).
2. Remaining: Rust load generator (#26), CLI (#31/#32), React UI (#17/#39–41), machine enrollment + mTLS (#35), and the physical-lab path (#33–38, hardware-gated).

## How to resume safely

On a fresh machine (e.g. the Linux host), follow [doc/contributing/LINUX_QUICKSTART.md](contributing/LINUX_QUICKSTART.md) to bring up the stack, seed a login, and verify a real RAPL run; in Claude Code the `/linux-start` command runs it.

1. Read `README.md`, this file, `AGENTS.md` (and `CLAUDE.md` for Claude agents), `doc/contributing/GITHUB_WORKFLOW.md`, and the relevant package README or design document.
2. Inspect `git status`, current branch, open PRs, and the chosen GitHub issue's acceptance criteria.
3. Use the repository's issue-linked branch convention. Use Rails generators and commands for Rails scaffolding.
4. Include an update to this file in every implementation commit with the new state, checks run, and next work. After each commit, verify the handoff is current before proceeding. Update the relevant README when its description changes, and keep issue and PR descriptions in sync.
