# VerdeFlow agent

The Rust agent runs a bounded sample workload (target role) or a **real local
measurement** (collector role, `--measure`) under its **assigned attempt**, scoped by the opaque attempt grant the control plane issues at run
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

## Real measurement (collector, #85)

`run_measured_attempt` (`vf-agent --measure`) makes the acquisition host measure
for real: fetch the spec (`GET /api/agent/attempts/:id/measurement_spec`,
operation `prepare`), report `start` and a `collect` heartbeat, run the measure
pipeline locally (`CommandMeasurer::python` → `<python> -m
verdeflow_collector.measure`, spec on stdin), and upload its output (`POST
/api/agent/attempts/:id/measurements`, operation `finalize`). The spec and output
pass through unparsed, so the crate stays std-only. The control plane checks the
stream against the commissioned channel, seals the canonical and native samples,
and recomputes the result itself; a failed measurement reports `fail`, and a
refusal at any step claims no success.

```sh
vf-agent --measure --attempt <id> --grant <vfgrant_…> --machine reg:host/<collector> \
  [--python $VERDEFLOW_PYTHON] [--repo-root $VERDEFLOW_REPO_ROOT] [--host 127.0.0.1 --port 3000]
```

The manifest must name the channel (`measurement.instruments[0].resource_id`) and
the collector host (`resources.collector_host`) so run start issues a collector
grant.

## Always-on device agent (`--daemon`)

On a lab machine such as a Raspberry Pi, `vf-agent --daemon` runs under systemd and stays connected:

- **Heartbeat.** Every 10 s it sends `POST /api/agent/device/heartbeat` with the host's **device token**
  (`vfdev_…`, created on the Devices page and valid until revoked). The token comes from `VF_AGENT_TOKEN` or
  `--token-file`, and the control plane address from `VF_CONTROL_PLANE=host:port` or `--host`/`--port`.
- **Assigned roles.** A run whose participant (target, collector, or load generator) is a host with an active
  token is queued for that host's agent. The heartbeat reply hands over the attempt grant, issued at that
  moment, and the daemon starts the role as a child `vf-agent` with the grant in `VF_AGENT_GRANT`, the same way
  the control plane's local launcher does.
- **Inventory** (`src/inventory.rs`). It covers OS, kernel, arch, board, CPU model, cores, frequency and governor,
  memory, firmware, and Python, Java, and Docker versions. It also detects measurement sources: the Pi 5 PMIC,
  PowerJoular, CodeCarbon, RAPL, and psutil. The daemon sends the inventory on start, about hourly, and when the
  reply asks for a refresh, but not while a role runs. Run `vf-agent --inventory` to print it.

To install it on a device, see [`packaging/README.md`](packaging/README.md). There,
`scripts/sync_to_device.sh` copies the agent to the device and `packaging/install-device-agent.sh` installs
the systemd service. Later, `scripts/update_device.sh <user>@<device>` updates it in one step: sync, build,
install and restart, without interrupting a run in progress. `scripts/remote_check.sh` is a one-off connection check that needs no token: it hands
you a single attempt grant to paste on the device.

## Cross-host coordination (#13/#36)

Every report carries the agent's own clock (`source_utc`), the round-trip time
of its previous report (`rtt_s`), and a stable `command_id` (`<role>:<op>`), so
the control plane can relate clocks, derive the measured window, and ignore
duplicates. Each participant sends `prepare` first, and retries while the control
plane answers "not yet" (`participants_not_ready`, `collector_not_acquiring`,
`target_not_running`, `load_still_applied`; timeout: `--ready-timeout`, default 60 s).
- **Target:** prepare → start → workload (`--workload-seconds N` keeps it busy)
  → stop (waits while a load generator is still applying load) → complete/fail.
- **Collector:** prepare → spec → start → collect → measure → upload.
- **Load generator** (`--load-seconds N`): prepare → start (once the target is
  running) → apply load for N s → stop → complete. Its start and stop define
  the measured window.
  - **HTTP load** (`--load-url http://host:port/base`, `--load-paths a,b`, `--load-concurrency N`, default 4): closed-loop GET workers, each on one HTTP/1.1 keep-alive connection, round-robin over the paths (`src/load.rs`, std-only, no TLS). The summary (requests, ok, HTTP and transport errors, req/s, latency p50/p95/p99/max) is reported as the `detail` of `complete` and shown on the run page.
  - **Without `--load-url`:** the phase is only timed, giving an idle baseline (the target runs, nothing loads it).
  - **Fixed rate:** with `rate_rps` (`http_load` 1.2.0), workers share one schedule at that total rate (an open loop). Latency counts from the scheduled time, and requests more than 10 ms behind schedule are counted as `late`.
  - **Manifest-driven** (`--load-generator`, the normal mode): fetches its load spec from the control plane, which is the manifest's `http_load` 1.1.0 request mix (method, path, JSON body, headers, weight), concurrency, warm-up, window, and whether the run is an idle baseline. It reports `warmup` (once the target runs), sends untimed warm-up load, then `start`, the window, `stop`, and `complete`, with per-request stats. See [`doc/protocol/LOAD_SERIES.md`](../../doc/protocol/LOAD_SERIES.md).

The grant can be passed in the `VF_AGENT_GRANT` environment variable instead of `--grant`, keeping it out of the process list (the series launcher does this).

**Heartbeats:** during long phases (the target's workload and stop wait, the
collector's measurement, the load phase) a background thread reports
`heartbeat` every `--heartbeat-interval` seconds (default 5; `0` disables), each
with its own command id (`<role>:heartbeat:<n>`). Heartbeats stop at the first
refusal or transport error and never decide the outcome.

See [`doc/protocol/CROSS_HOST_COORDINATION.md`](../../doc/protocol/CROSS_HOST_COORDINATION.md).

## Build, test, run

```sh
cargo test       # 28 tests (1 clock + 8 lifecycle + 6 loop + 8 measure + 5 transport)
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo run --bin vf-agent   # drives one simulated attempt and prints the report
```

The grant's `machine_identity` is the host resource id until mTLS enrollment
(#35) binds it to a certificate identity.
