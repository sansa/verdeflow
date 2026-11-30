# Security policy

VerdeFlow measures the energy use of software and runs submitted code and
workloads on shared physical equipment. We take security and measurement
integrity seriously and welcome private reports of vulnerabilities.

## Scope

This policy covers the public VerdeFlow monorepo: the Rails control plane in
`apps/control_plane`, the planned agents, collectors, analysis jobs, CLI, and
web UI, and the supporting configuration in this repository. The intended
security design and trust boundaries are described in
[`doc/SECURITY_ARCHITECTURE.md`](doc/SECURITY_ARCHITECTURE.md); that document is
the engineering design, while this file is the reporting policy.

The project is in early development. Many controls in the security architecture
are requirements and verification targets, not deployed protections. Reports
that identify gaps against that design are in scope.

## Reporting a vulnerability

**Do not open a public issue, pull request, or discussion for a suspected
vulnerability.** Public disclosure before a fix puts users and lab equipment at
risk.

Report privately using **GitHub private vulnerability reporting**: open the
repository's **Security** tab and choose **Report a vulnerability**. This opens
a private advisory visible only to you and the maintainers.

> Maintainers: enable private vulnerability reporting under
> **Settings → Code security and analysis** so this path is available. If you
> also publish a dedicated security contact address, add it here.

Please include, where you can:

- A description of the issue and the component or endpoint affected.
- Steps to reproduce, a proof of concept, or a minimal manifest or request.
- The impact you believe it has, including any effect on measurement validity,
  project isolation, machine identity, or physical lab safety.
- Your assessment of severity and any suggested remediation.

Do not access or modify data that is not yours, run denial-of-service tests
against shared infrastructure, or operate physical lab hardware or power
controls as part of testing.

## What to expect

- We aim to acknowledge a report within a few business days.
- We will confirm the issue, assess severity, and keep you updated on progress
  toward a fix.
- We will credit reporters who wish to be named once a fix is available, and
  coordinate disclosure timing with you.

## Supported versions

VerdeFlow has not yet published a release. Until a first release and a stated
support window exist, security fixes are made against the `main` branch.

## Handling of confidential material

Some research material (for example the Git-ignored
`doc/internal/` documents) is confidential and is deliberately excluded from
this public repository. Do not include confidential documents, credentials, or
personal data in a vulnerability report; describe the problem instead.
