# VerdeFlow target agent

The Rust target agent runs a bounded sample workload under its **assigned
attempt**, scoped by the opaque attempt grant the control plane issues at run
start (#62) and fenced by the attempt's lease (#24). This crate is the agent
logic and a demo driver; Raspberry Pi commissioning and power actions are out of
scope.

Dependency-free (std only), so it builds offline.

## What it enforces

- **Identity + assignment** — `enroll` requires the grant to be for this
  machine; `accept` takes an assignment only when it is the grant's attempt and
  every target resource is within the grant (otherwise `WrongAttempt` /
  `ResourceNotGranted`).
- **Idempotent lifecycle** — `start` / `progress` / `stop` / `fail` carry a
  command id; replaying the same id is a no-op, and an out-of-order command is an
  invalid transition.
- **Honest run report** — a simulated run captures the workload version, the
  timing boundaries, host facts (arch/os/family), and the exit status.
- **No success when cancelled, stale, or expired** — `report_completion` refuses
  (and marks the attempt failed) if the attempt was cancelled, the grant is
  fenced by a newer lease (a higher current fencing token), the grant expired, or
  the workload exited non-zero.

## Transport

`ControlPlaneClient` reports an attempt operation to the control plane's
agent endpoint (`POST /api/agent/attempts/:id/events`, #67), presenting the
agent's grant as `Authorization: Bearer <vfgrant_…>` with a JSON
`{machine_identity, operation}` body. The response **status** carries the
decision: `2xx` authorized (`authorized()`), `409` fenced by a newer lease
(`fenced()`), `401/403/422` refused. It is a minimal std-only HTTP/1.1 client, so
the crate stays dependency-free and builds offline; TLS/mTLS (#35), retries, and
connection reuse are future work.

## Live loop

`run_attempt` drives one attempt against a running control plane: report `start`,
run the bounded workload, report `complete` (or `fail`) — each over the transport
to the grant-authorized endpoint (#67). The control plane is the state authority:
a refusal (fenced, forbidden, …) at any step yields a non-success outcome and no
`complete` is claimed. The `vf-agent` binary runs it when given
`--attempt <id> --grant <secret> [--host --port --machine]`; otherwise it runs
the in-process demo. `scripts/live_e2e.sh` drives a real agent against a running
server and asserts the attempt reaches `succeeded`.

## Build, test, run

```sh
cargo test       # 15 tests (8 lifecycle + 4 loop + 3 transport)
cargo fmt --check
cargo clippy -- -D warnings
cargo run --bin vf-agent   # drives one simulated attempt and prints the report
```

The grant's `machine_identity` is the host resource id until mTLS enrollment
(#35) binds it to a certificate identity.
