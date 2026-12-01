# Production deployment placeholder

Kubernetes is the intended production runtime. `compose.prod.yml` records the
current web/worker image and environment contract only; it is not a production
deployment or a substitute for Kubernetes manifests.

Before a production deployment, define and review:

- A pinned control-plane image and separate web and Solid Queue worker Deployments.
- A one-shot database preparation or migration Job. The generated Rails Docker
  entrypoint currently prepares the database when the web server starts; remove
  that behavior before running multiple web replicas.
- A Service and Ingress with TLS, and `/up` readiness and liveness probes.
- Kubernetes Secrets or an external secret manager for `RAILS_MASTER_KEY` and the
  installation's `config/credentials/production.yml.enc` (created with
  `bin/setup-credentials production`; holds `secret_key_base`, Active Record
  encryption keys, and SMTP settings; never committed), plus the primary,
  cache, queue, and cable PostgreSQL connection URLs.
- External PostgreSQL databases, persistent artifact storage, backup and
  restore procedures, resource limits, and network policies.

Machine enrollment, mTLS, workload isolation, and lab access controls in
[`doc/SECURITY_ARCHITECTURE.md`](../../doc/SECURITY_ARCHITECTURE.md) must be
implemented and verified before a physical lab is opened to remote users.
