# VerdeFlow security architecture

**Status:** Proposed security design. The control plane now has an in-progress API-only human authentication and project authorization implementation on issue [#20](https://github.com/sansa/verdeflow/issues/20). The machine identity, collector, analysis, lab, and deployment controls below remain requirements and verification targets, not claims of deployed security. See [Project status](PROJECT_STATUS.md) for the current branch state.

**Scope:** The public Rails control plane, React UI, CLI, Rust target and load-generator agents, Python meter collectors and analysis jobs, PostgreSQL, artifact storage, and the physical lab. The [lab specification](research/VERDEFLOW_LAB_SPEC.md) remains the source for physical safety and research requirements. A separate repository-level `SECURITY.md` should eventually explain private vulnerability reporting; this document is the engineering design.

## Security goals and trust boundaries

VerdeFlow accepts user-supplied code and workloads while controlling shared physical equipment. Assume submitted code, workload parameters, source repositories, meter files, and artifact metadata can be malicious or malformed. A successful experiment must not grant access to another project, the controller, instruments, power controls, or another run's data.

| Boundary | Principal | Allowed capability |
| --- | --- | --- |
| Browser/CLI to control plane | Authenticated human or personal token | Project-scoped reads and actions permitted by role |
| Control plane to target | Registered Rust target agent | Prepare/execute only its assigned run attempt on its host |
| Control plane to generator | Registered Rust generator agent | Apply only its assigned workload and report achieved load |
| Control plane to acquisition host | Registered Python collector | Operate only its assigned commissioned instrument/channel |
| Analysis job to evidence | Isolated Python worker | Read specified sealed inputs and write versioned outputs |
| Submitted workload to lab | Untrusted process/container | Declared target resources and explicitly allowed network destinations |

Machines initiate outbound connections to the controller. No agent or collector receives general PostgreSQL credentials or arbitrary controller access. The controller must be reachable only through a trusted TLS endpoint; administrative and lab-management interfaces have separate network access rules.

## Human authentication and authorization

1. The community installation starts with Rails-managed local accounts, password reset, and server-side session revocation. Institutional OIDC can be added without changing VerdeFlow's internal roles. An identity provider proves who a user is; VerdeFlow still decides what that user may do.
2. Browser requests use same-origin HTTPS and secure, HTTP-only, SameSite session cookies. Keep permanent research data and secrets out of cookies. Enforce CSRF protection on state-changing cookie-authenticated requests. Do not place browser tokens in local storage.
3. CLI/API users receive individually named, expiring, revocable personal tokens with explicit scopes and project access. Display a token once, store only a verifier/hash server-side, and never put it in URLs or logs. Tokens do not bypass object authorization.
4. Roles are `viewer` (read permitted results), `researcher` (submit and manage own experiments), `project_maintainer` (manage project membership and runs), `lab_operator` (commission paths and perform guarded maintenance), and `system_admin` (installation administration). A user may have different roles in different projects. Lab power and electrical configuration are never granted by project membership alone.
5. Every query and mutation for a project, manifest, run, device, artifact, or outlet is authorized server-side for the acting principal and the specific object. Scope collection queries before applying pagination or filters. Deny by default; record negative cross-project tests for every route family.
6. Packwerk keeps the authorization and domain packages visible, but package boundaries are not a substitute for route-level and service-level policy checks. Background jobs re-evaluate current permissions or use a narrow immutable system grant, rather than inheriting an unchecked browser identity.

## Machine enrollment and transport

Each target, generator, and collector has a distinct machine identity and role. Use mutual TLS (mTLS) for machine-to-controller HTTPS. A local deployment may operate its own small certificate authority; a hosted deployment may use managed private PKI. The TLS termination layer validates client certificates and passes verified identity to Rails only over a trusted local channel. Rails must never trust a client-supplied identity header from the public internet.

Enrollment flow:

1. A lab operator creates a short-lived, one-use enrollment request for a specific host and role. The operator verifies the physical host and intended resource mapping out of band.
2. The host generates its private key locally and submits a certificate signing request. The private key is not sent to VerdeFlow and is readable only by the agent/collector service account.
3. The operator approves the identity and associates it with registered resources. The issued certificate has a limited lifetime and a stable machine identifier; renewal and revocation are supported.
4. A lost, replaced, or compromised host is revoked and its active run grants are invalidated. Renewal does not silently change its authorized role or instrument mapping.

Use separate test and production CAs and reject test credentials in production. Log certificate identity and revocation events without logging private keys or enrollment secrets. mTLS authenticates the machine; it does not by itself authorize a run action.

## Run-scoped grants and state integrity

PostgreSQL owns reservations, run state, attempt IDs, lease expiry, and fencing. Solid Queue wakes or reconciles work; queue ownership is not a measurement lease. A logical run may have several execution attempts, while a research repetition is an explicitly requested new run.

After an atomic reservation, the controller issues each participant a short-lived **opaque attempt grant**. Store only its hash and bind it to the mTLS machine identity, role, run ID, attempt ID, permitted resource IDs, allowed operations, and expiry. Grants are rotated or revoked on cancellation, failure, reassignment, and lease expiry. A participant must present both its machine identity and its current grant for preparation, progress, stop, artifact, and completion operations.

Every mutation checks the current attempt and fencing value inside the relevant transaction. Commands and responses have unique IDs and idempotency behavior. A duplicate request may return the previous result; an old or cross-assigned request fails. Late messages cannot complete or overwrite a newer attempt. Uncertain cleanup quarantines resources until reconciliation. Keep a durable audit event for state changes and rejected stale operations.

## Component permissions

| Component | May do | Must not do |
| --- | --- | --- |
| Target agent | Fetch declared source/build inputs, prepare an isolated workload, execute and report its assigned attempt | Read meter credentials, reserve another run, access the control database, or operate power outlets |
| Generator agent | Run the declared load plan and report achieved requests/errors for its attempt | Run on the measured target by default or claim collector privileges |
| Collector | Validate commissioned settings, acquire from its assigned instrument/channel, seal raw data, and upload evidence | Execute user workload code, change arbitrary voltage/outlet settings, or read unrelated artifacts |
| Analysis worker | Read sealed inputs for one analysis job, calculate versioned outputs, and return artifacts | Access device APIs, production secrets, user sessions, or arbitrary network destinations |

Collector configuration is allowlisted from commissioned resource records. User manifests select approved paths; they never supply arbitrary electrical settings. Sensitive power actions require `lab_operator` authorization, a verified outlet-to-resource mapping, and an interlock against another active reservation. Hardware commissioning and electrical safety require local review beyond software tests.

## Workload and analysis isolation

Treat user repositories, containers, benchmark scripts, and uploaded datasets as untrusted. Run workloads on dedicated target or generator hosts as a non-root service account under a restricted OCI runtime. Prefer rootless containers when host capabilities permit. Disallow privileged containers, host PID/network namespaces, host filesystem mounts, and the container engine socket. Apply CPU, memory, process, disk, duration, and network limits; test that limits are actually enforced on the selected Pi and x86 hosts.

Keep controller, database, object store administration, meter USB, power-control interfaces, and management networks unreachable from the workload network. Allow only declared workload destinations. Give each attempt an ephemeral workspace; scrub it after completion and quarantine on uncertain cleanup. Workload secrets, if genuinely required, are short-lived and scoped to that attempt; they never appear in manifests, exported evidence, command lines, or logs.

Run analysis in a separate unprivileged container or process with resource limits. Stage verified input artifacts read-only, disable outbound network access during computation, and collect output files through a controlled runner. Do not execute code supplied in measurement artifacts. Validate parsers and file sizes before processing. Pin the analysis image/dependency versions and record their digests in every result.

## Artifacts and data protection

Retain original instrument files and normalized Parquet samples. An artifact record contains project/run/attempt ownership, format, byte count, digest, source identity, timestamp basis, measurement boundary, and retention policy. A file becomes **sealed** only after complete upload, size/digest verification, and malware/content-type checks appropriate to its format. An interrupted or mismatched upload remains unusable evidence.

For direct object uploads, issue a short-lived destination restricted to one object key, method, and expected size/checksum. Treat signed URLs as bearer secrets: do not log them, include them in exported manifests, or expose them to another project. Reads go through project authorization or equally scoped short-lived downloads. Encrypt transport, storage, and backups; keep keys and storage administration separate from agent identities. Raw research evidence is retained according to an explicit policy and never silently replaced by downsampled previews.

Minimize personal data in logs, results, and public example datasets. Public exports require a separate release review for participant data, private repository URLs, source content, internal network details, and confidential lab documents. The Git-ignored `doc/internal/` material is not publishable by routine contribution workflow.

## API, network, and deployment controls

- Version the public and machine APIs, validate input schemas and sizes, and enforce rate, upload, and execution quotas. OpenAPI describes external contracts; examples include rejected requests.
- Keep the React UI and browser API on the same origin where possible. Set a restrictive CORS policy, security headers, and content-security policy appropriate to the built UI.
- Put the Rails API, Solid workers, PostgreSQL, and object storage on private service networks. Expose only the required HTTPS entrypoint. Keep meter USB and power-control interfaces on the acquisition/management hosts.
- Separate development, test, and production identities and data. Never use development defaults or sample credentials in a deployed lab.
- Patch supported runtimes and dependencies, scan repository changes for secrets and known vulnerabilities, and require reviewed PRs and passing checks on `main`.
- Back up PostgreSQL, artifact objects, configuration, and PKI recovery material with access controls. Rehearse restore and verify that retained run evidence survives it.

## Audit, monitoring, and response

Audit authentication failures, token/certificate issuance and revocation, role changes, enrollment, commissioning, reservations, run state, power actions, artifact access, and administrative recovery. Include actor, resource, attempt, timestamp, and outcome; omit token values, private keys, signed URLs, and workload secrets. Protect audit records from ordinary project users and define retention separately from research artifacts.

Alert on repeated auth failures, unexpected device identity, expired/revoked cert use, stale-attempt writes, missing acquisition coverage, upload failures, low logging-host disk, anomalous power actions, and unreconciled leases. A response runbook must support revoking a human token or machine cert, stopping new assignments, quarantining affected resources, preserving evidence, and restoring from a known-good state. Publishing a security advisory follows the separate vulnerability reporting policy.

## Required verification before the first physical run

| Scenario | Expected result |
| --- | --- |
| User guesses another project's run or artifact ID | Denied on read, export, update, and download |
| Viewer submits a run or changes an outlet | Denied and audited |
| Target presents a collector certificate, or collector claims another channel | Denied before work starts |
| Agent replays an expired grant or reports for an old attempt | Denied without changing the current run |
| Two workers reserve the same meter channel | At most one complete reservation succeeds |
| Upload is truncated, oversized, or has the wrong digest | Artifact is not sealed or used in a valid result |
| Collector disconnects or measurement samples are missing | Measurement is failed/partial, never silently valid |
| Workload tries to access controller, database, meter, or container socket | Network/host access denied |
| Analysis input contains malformed or hostile data | Worker fails within limits without affecting the control plane |
| Machine cert is revoked during a run | Further writes fail; run enters recovery/quarantine as appropriate |
| Backup is restored | Access policy and artifact digests still verify |

The first release requires automated negative authorization and lease tests, workload-isolation tests on the chosen hosts, and a reviewed physical commissioning record. Security review and penetration testing should target the public API, enrollment flow, artifact downloads, and workload sandbox before opening the lab to untrusted remote users.

## Implementation sequence

1. Define roles, permission matrix, machine protocol, and threat model alongside the manifest and run schemas.
2. Implement human authentication and project-scoped authorization in Rails, including cross-project negative tests.
3. Implement machine enrollment, mTLS termination, resource mapping, and certificate lifecycle.
4. Implement attempt grants, fenced mutations, artifact upload authorization, and recovery tests.
5. Isolate target/generator workloads and analysis; verify network and resource limits on actual hosts.
6. Commission the first physical path and complete the verification table above before remote access.

## References

- [Rails security guide](https://guides.rubyonrails.org/security.html) — sessions, cookies, CSRF, and application security.
- [OWASP API Security Top 10](https://api-security.owasp.org/editions/2023/en/0x11-t10/) — object and function authorization, authentication, and resource consumption.
- [RFC 8705](https://datatracker.ietf.org/doc/html/rfc8705) — mutual TLS client authentication and certificate-bound token concepts. VerdeFlow's opaque attempt grant is its own application design, not an OAuth token implementation.
- [OWASP Secrets Management Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Secrets_Management_Cheat_Sheet.html) — least privilege, rotation, revocation, and logging.
- [Docker rootless mode](https://docs.docker.com/engine/security/rootless/) — reduced runtime privilege; verify host-specific constraints.
