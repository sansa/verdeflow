# ADR-0004: Transactional experiment records and reproducible evidence

- **Status:** Accepted direction; storage adapters are incomplete
- **Date:** 2026-12-13
- **Issue:** [#5](https://github.com/sansa/verdeflow/issues/5)

## Context

An experiment must preserve what was requested, what each participant observed,
and how each result was derived. Updating a manifest or replacing a raw file
after a run would make its result difficult to reproduce. Time-series queries
also need to remain tied to the instrument, time basis, measurement boundary,
and quality information that produced them.

## Decision

Use **PostgreSQL** for control-plane records, experiment metadata, run/attempt
state, and resource reservations. An accepted manifest is immutable; revisions
create new records. Store its RFC 8785 digest, schema version, and provenance.
Keep reservations and lease/fencing state in the same transactional authority
as run transitions.

Preserve both forms of measurement evidence:

1. Retain the instrument's native recording as raw evidence.
2. Normalize observations to the instrument-independent canonical sample
   schema; use **Parquet** for durable normalized sample artifacts and retain
   the schema/analysis version and source digests needed to reproduce results.

Use an **S3-compatible object-store interface** for durable artifacts. Use
MinIO as the local development target so upload and object-key behavior can be
exercised without production credentials. Metadata and object bytes remain
separate: the database records ownership, size, digest, and seal status; an
artifact is usable only after its complete bytes and digest are verified.

Defer a separate time-series database. The current workload is organized
around project-scoped experiments and immutable evidence, and PostgreSQL
already owns the transactional metadata and reservations. A second database
would add consistency, backup, access-control, and operations paths before a
measured query or ingest need requires them.

## Consequences and revisit evidence

Raw files are never silently replaced by summaries, and derived results can
refer to sealed inputs and versioned analysis. PostgreSQL remains the source of
truth for identities and state; object storage is not a transaction manager.
The time-series decision may be revisited when representative ingest and query
benchmarks show PostgreSQL cannot meet documented latency, retention, or
capacity requirements and an alternative improves those workloads without
weakening provenance or restore procedures.

## Current implementation

Accepted-manifest immutability and database-backed run records exist. The
current `EvidenceStore` writes locally; MinIO is present in development Compose
but is not yet wired as the artifact backend. The S3-compatible adapter,
Parquet serialization, and object-transfer path remain follow-up work. JSON
fixtures and schema examples do not change the intended durable artifact
format. See [experiment persistence](../design/EXPERIMENT_PERSISTENCE.md),
[manifest and instrument model](../design/MANIFEST_AND_INSTRUMENT_MODEL.md),
[control-plane storage notes](../../apps/control_plane/README.md), and
[project status](../PROJECT_STATUS.md).
