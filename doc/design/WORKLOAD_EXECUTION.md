# Workload execution model

**Status:** Implemented for device agents (December 2026): the `target` block gained `repository`, `tag`, and `dependencies` (with `added_latency_ms`); tags are pinned to digests when a manifest is written; a series deploys the pinned images with docker compose on the target machine's device agent, with the project's registry login, and starts its runs once the readiness probe passes. See `DeploymentSpec`, `DeploymentRunner`, and `apps/agent/src/deploy.rs`. Originally proposed in issue [#65](https://github.com/sansa/verdeflow/issues/65). It defines how the target agent ([#25](https://github.com/sansa/verdeflow/issues/25)) actually runs the software under test, and adds a `target` run-spec block to the manifest ([#4](https://github.com/sansa/verdeflow/issues/4)). It fits the [manifest and instrument model](MANIFEST_AND_INSTRUMENT_MODEL.md), the [measurement protocol](../protocol/MEASUREMENT_PROTOCOL.md), and the isolation requirements in [`SECURITY_ARCHITECTURE.md`](../SECURITY_ARCHITECTURE.md).

## The problem

The manifest already pins the software under test's **identity** (`source`: repo + commit) and **build** (`build.image_digest`, `build_command`, `toolchain`), the **host** (`resources.target`), the **timing** (`method`: warmup/measurement/cooldown), and the **load** (`workload`: the load-driver plugin). What it does **not** describe is how the agent **launches and operates** the target during the run: the entrypoint, environment, ports, and — most importantly — **how to tell the app is ready**. Without that, the agent must assume a conventional entrypoint and guess readiness, and the measurement window can start before the app is serving. For a Spring Boot service that takes tens of seconds to boot a JVM and Spring context, that difference is the difference between a reproducible result and noise.

## Principle: the execution contract is a pinned OCI image, not a Dockerfile

The agent runs a **container image addressed by digest** (`sha256:…`), never a Dockerfile and never ad-hoc source it has to figure out how to run. The image is the unit of reproducibility: whatever the project is — a Dockerfile app, a Spring Boot service needing a JVM, a Python API — all of its dependencies are **baked into the image at build time and pinned forever by digest**. The agent's job is "pull image `sha256:…`, launch it this way, wait until it is ready" — it never installs a runtime or resolves dependencies on the measured host.

Heterogeneous projects converge to the same contract via the build phase:

| Project | Build method → image | Agent at run time |
| --- | --- | --- |
| Has a Dockerfile | `docker build` → digest | run the digest |
| Spring Boot, no Dockerfile | Jib / Cloud Native Buildpacks → digest (JVM + deps baked in) | run the digest |
| Bare binary or script | minimal base image → digest | run the digest |

"Needs Java and other dependencies installed" is therefore a **build-time** concern that produces an immutable image — never a host-provisioning concern at run time. A **tag is not enough**: only a digest is immutable, so the manifest pins the digest.

## Two specs, not one

A single "workload" field conflates two different things; they are kept separate:

- **Target run spec** — how to launch and operate the *software under test* (image, entrypoint, env, ports, readiness, limits, stop). Owned by the target agent. **This is the new `target` block.**
- **Workload (load) spec** — the *load applied to* the target (e.g. `http_load`: rps, concurrency). Owned by the load generator ([#26](https://github.com/sansa/verdeflow/issues/26)); it is the existing `workload` plugin in the manifest.

The target agent runs the target; the load generator drives it; the collector measures. Collocating the two is an explicit, declared choice (`method.collocate_generator`), off by default.

## The `target` run-spec block

Added to `manifest.schema.json` as an **optional** block (additive, backward compatible). Shape:

```jsonc
"target": {
  "image_ref": "sha256:…",          // the pinned image; required when target is present
  "command": ["java"],               // optional entrypoint override
  "args": ["-jar", "/app/app.jar"],
  "env": { "SPRING_PROFILES_ACTIVE": "measured" },  // non-secret only
  "ports": [8080],
  "readiness": {                      // how the agent knows the app is up
    "kind": "http",                  // http | tcp | log | exit
    "port": 8080, "path": "/actuator/health", "status": 200,
    "timeout_s": 120, "interval_s": 2
  },
  "limits": { "cpu_cores": 4, "memory_mb": 2048, "pids": 512, "disk_mb": 4096, "time_s": 900 },
  "stop": { "signal": "SIGTERM", "grace_s": 30 },
  "workdir": "/app",
  "run_as": "nonroot"
}
```

- **`readiness`** replaces "guess a warmup time" with a real signal: an HTTP probe returning a status, a TCP connect, a log-line pattern, or a clean process exit (for batch workloads). The measurement window may only begin after readiness.
- **`limits`** are the explicit CPU / memory / pids / disk / time bounds; the agent runs the container under these and the isolation policy (deny controller and meter access, declared network egress only). They mirror the orchestrator's `IsolationPolicy` and belong in the manifest so they are part of the reproducible, immutable record.
- Secrets are never placed in `env` here; short-lived scoped secrets, if genuinely required, are delivered out of band (security architecture).

## Lifecycle placement (reproducibility-critical)

```
build      → off the measured host (or in CI); produces + records the image digest   [NOT measured]
prepare    → target agent pulls/loads the pinned image on the target host            [NOT measured]
warmup     → start the container, poll readiness, let it reach steady state           [excluded]
MEASURE    → the collector acquires while the load generator drives the ready target  [the window]
teardown   → stop (signal + grace), capture exit status + logs, scrub the workspace
```

Building must be **outside** the measured window and preferably **off the target host**: build energy is not workload energy, and building untrusted code on the measurement host is a security risk. The target host only *runs* a pre-pinned image during the window (security architecture: "prepare an isolated workload … execute and report its assigned attempt").

## Reproducibility

A run reproduces when three things are pinned, all of which the contract already records or now records:

1. **Source** — repo + exact commit (`source.commit`).
2. **Image digest** — the exact bytes that ran (`build.image_digest` / `target.image_ref`), immutable.
3. **Observed environment** — the actual host arch/OS/kernel, the container runtime and image digest, CPU governor, etc., in [`environment.schema.json`](../../schemas/v0.1/environment.schema.json).

Readiness-gated start means two runs of the same image begin measuring at the **same boot state**, not at a wall-clock guess.

## Boundary caveat

Running under a container runtime adds overhead (the OCI runtime, JVM warmup for Spring Boot, etc.). That overhead is **part of the declared measurement boundary**, recorded in the result, not hidden. "Energy of this app" means "energy of this image under this runtime on this host at this boundary" — exactly what should be reproducible, but not a context-free number. The boundary is declared by the instrument/capability descriptor and carried into the result.

## Open questions

- Build-system integration: whether VerdeFlow drives the build (Dockerfile/Jib/buildpacks) or only consumes a digest produced upstream (CI). v0.1 consumes a digest; the build driver is a later plugin.
- Where the readiness probe runs from (the agent on the target host vs the load-generator host) when the app is not loopback-reachable.
- Multi-container targets (app + sidecar/db) and whether the measured boundary includes dependencies — a compose/pod-level target spec is a future extension.
- Whether `target.limits` supersedes or is reconciled with the orchestrator `IsolationPolicy` once both exist in code.

## References

- [`MANIFEST_AND_INSTRUMENT_MODEL.md`](MANIFEST_AND_INSTRUMENT_MODEL.md) — manifest spine + typed payloads the `target` block sits beside.
- [`MEASUREMENT_PROTOCOL.md`](../protocol/MEASUREMENT_PROTOCOL.md) — windows, boundaries, and validity the run must respect.
- [`SECURITY_ARCHITECTURE.md`](../SECURITY_ARCHITECTURE.md) — workload isolation, resource limits, and no controller/meter access.
