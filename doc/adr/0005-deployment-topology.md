# ADR-0005: Separate control-plane deployment from lab participants

- **Status:** Accepted direction; production deployment is not complete
- **Date:** 2026-12-13
- **Issue:** [#5](https://github.com/sansa/verdeflow/issues/5)

## Context

The Rails control plane handles user-facing requests and durable coordination;
target workloads and meter access run on machines with different trust and
hardware boundaries. A local research installation must be reproducible, while
a hosted installation needs independent web, queue, database, and artifact
storage lifecycles.

## Decision

Keep the control plane, its web process, queue workers, PostgreSQL, and artifact
storage as distinct deployment roles. The control plane exposes the required
HTTPS entrypoint; databases, queue services, and object-store administration
stay on private service networks. Run target and generator agents on their
assigned hosts, and run collectors on commissioned acquisition hosts. Isolate
untrusted workload execution from the control plane and analysis.

For local development, use Compose for PostgreSQL and MinIO while Rails runs on
the developer host; agents and Python components can be exercised separately.
For a hosted production deployment, Kubernetes is the intended target with
separate web and Solid Queue worker deployments, external PostgreSQL, persistent
artifact storage, secrets, TLS ingress, health probes, and backup/restore
procedures. Kubernetes is not a prerequisite for a small self-hosted lab when
its deployment can meet the same durability, isolation, and recovery
requirements.

## Consequences and revisit evidence

No web replica may own migrations implicitly; production database preparation
must be a controlled one-shot operation. Agent and collector availability is
independent of web-worker scaling, but requires enrollment, credential rotation,
and recovery procedures. Kubernetes remains a target rather than a claim about
the current production state.

Reconsider the hosted Kubernetes target if an evaluated deployment environment
shows that it increases operational risk or cost without providing the needed
isolation, scaling, and recovery properties. Compare a working deployment,
restore rehearsal, security boundaries, and measured operator burden; do not
decide from framework preference alone.

## Current implementation

Local Compose provides PostgreSQL and MinIO. Rails can run locally and the Rust
agent has a systemd packaging path for lab hosts. `compose.prod.yml` is only a
configuration placeholder; Kubernetes manifests, production storage, secrets,
backup/restore, mTLS, and physical-lab access controls still need implementation
and verification. See the [local run guide](../RUNNING_EXPERIMENTS.md),
[Kubernetes deployment plan](../../deploy/kubernetes/README.md),
[agent packaging](../../apps/agent/packaging/README.md), and
[security architecture](../SECURITY_ARCHITECTURE.md).
