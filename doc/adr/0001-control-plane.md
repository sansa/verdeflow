# ADR-0001: Rails modular control plane

- **Status:** Accepted; implementation is in progress
- **Date:** 2026-12-13
- **Issue:** [#5](https://github.com/sansa/verdeflow/issues/5)

## Context

VerdeFlow coordinates experiment plans, immutable manifests, resource
reservations, attempts, access control, and results. These operations need one
authority for transactional state. The repository already has an API-only
Rails 8.1 application, PostgreSQL persistence, and Packwerk packages. Queueing,
cache, and cable services use Solid adapters backed by PostgreSQL. The browser
client is a separate React/TypeScript/Vite application.

## Decision

Keep the control plane as a **Ruby on Rails 8.1 API-only modular monolith**.
Use Packwerk to make domain boundaries visible. PostgreSQL owns durable
experiment state and resource reservations; Solid Queue schedules work but is
not itself the reservation or lease authority. Solid Cache and Solid Cable
remain Rails services backed by PostgreSQL. Keep the React/TypeScript/Vite UI a
separate client over the documented API.

Use Rails for the control plane rather than introducing NestJS as a second
application framework. The current domain, authorization rules, persistence,
and jobs already live in Rails. A parallel NestJS service would duplicate those
boundaries and add another deployment, authorization, and transaction path
without an identified requirement.

## Consequences and revisit evidence

Domain changes can use one transaction boundary and one authorization model;
Packwerk packages, rather than network calls, provide the first separation
between control-plane domains. UI deployment can evolve independently. The
monolith must continue to keep package dependencies directed and must not
execute untrusted experiment workloads inside the web process.

Reconsider a separate service, including NestJS, only when a named component
has an independent scaling, availability, ownership, or release requirement
that cannot be met by the modular monolith. Record representative load or
operational evidence, the proposed service boundary, and the cost of duplicating
state and authorization before splitting it.

## Current implementation

The Rails control plane, PostgreSQL-backed records, Solid services, and initial
JSON APIs exist. The exact public route shapes remain an initial, unstable
contract; production Kubernetes deployment and several machine-security
controls are not complete. See the [control-plane guide](../../apps/control_plane/README.md),
[project status](../PROJECT_STATUS.md), and
[security architecture](../SECURITY_ARCHITECTURE.md).
