# ADR-0003: Versioned HTTPS and JSON interfaces

- **Status:** Accepted direction; stable API versioning is not implemented
- **Date:** 2026-12-13
- **Issue:** [#5](https://github.com/sansa/verdeflow/issues/5)

## Context

Humans, CLI clients, machine agents, and collectors need explicit request and
response contracts. Experiment manifests and measurement records also need to
remain interpretable after clients and software evolve. The current OpenAPI
document describes a useful initial API, but the control-plane README explicitly
says its route shapes are not yet a stable public contract.

## Decision

Use **HTTPS with JSON** for public and machine control interfaces. Describe
request, response, error, and authentication shapes in OpenAPI 3.1. Publish a
versioned OpenAPI contract for every stable API release: additive, backward
compatible changes stay within a major contract version; incompatible changes
receive a new major version and corresponding specification. Versioned resource
schemas remain addressable by their contract version. The current `0.1.0`
OpenAPI document and `/api` routes are a development contract, not a promise of
a stable `/v1` surface; the exact public URL version prefix must be settled
before the first stable API release.

Machine participants initiate outbound HTTPS requests. Their endpoints use
attempt-scoped grants and machine identity, separate from human sessions and
project tokens. mTLS is the intended machine-identity layer, but is not yet
implemented. A grant authorizes only the named attempt, resources, operations,
and expiry; PostgreSQL lease fencing remains authoritative.

An accepted manifest is immutable. Its digest uses RFC 8785 JSON
Canonicalization, and it records the manifest schema version. Plugin payloads,
measurement samples, results, and run records each carry or reference their
own versioned schemas, so a later implementation can validate and reproduce an
older run without silently rewriting its inputs.

## Consequences and revisit evidence

Clients must negotiate against published contracts rather than infer behavior
from controller code. Breaking API or schema changes require an explicit new
major contract and preserved documentation for prior supported versions. The
current `/api` endpoints must not be advertised as stable until URL versioning,
compatibility support, and OpenAPI release automation are implemented.

Revisit the transport only if a documented client requirement cannot be met by
HTTPS/JSON, or measured payload/streaming limits show that a separate transfer
protocol is necessary. Any replacement must preserve scoped authorization,
schema validation, idempotency, and auditable outcomes.

## Current implementation

The repository has an OpenAPI 3.1 document at
[`apps/control_plane/doc/openapi.yaml`](../../apps/control_plane/doc/openapi.yaml),
and manifest/measurement schemas under `schemas/v0.1/`. The routes are
explicitly provisional; mTLS and a stable major-version route are future work.
See the [manifest and instrument model](../design/MANIFEST_AND_INSTRUMENT_MODEL.md)
and [security architecture](../SECURITY_ARCHITECTURE.md).
