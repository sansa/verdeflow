# Cross-host coordination v1.0.0

**Status:** v1.1.0, with load generator gating and heartbeats; first slice of [#13](https://github.com/sansa/verdeflow/issues/13) / [#36](https://github.com/sansa/verdeflow/issues/36). This describes how the participants of one attempt, on separate hosts, coordinate so that the measured window is defined by evidence and an incomplete physical run can never yield a valid result. The participants are the target (runs the workload), the collector (acquires energy), and optionally a load generator. Each holds its own attempt grant (#62) over the run's lease (#24).

Code: `Coordination` (`apps/control_plane/app/services/coordination.rb`), `Api::Agent::EventsController`, `Api::Agent::MeasurementsController`, `Experiments::ParticipantEvent`, and the Rust agent's `runner.rs`. Analysis windowing is in `verdeflow_analysis` 0.3.0.

## 1. Participants and events

The expected participants of an attempt are the roles its grants were issued to. Every accepted report is recorded as a participant event, with:
- the role and machine;
- the operation;
- `source_utc`: when it happened, on the participant's own clock;
- `received_at`: when the control plane received it;
- `rtt_s`: the round-trip time of the participant's previous report;
- `command_id`.

Events are append-only. The window, clock relations, and verdict are all derived from them.

## 2. Protocol

| Step | Who | Rule |
| --- | --- | --- |
| `prepare` | every participant | Acknowledges the attempt and carries the participant's clock sample. |
| `start` | every participant | **Refused (409 `participants_not_ready`, listing `missing`) until every participant has acknowledged.** |
| `start` | target | **Refused (409 `collector_not_acquiring`) until every collector has started**, so acquisition covers the window. |
| `start` | load generator | **Refused (409 `target_not_running`) until the target has started**, so load is only applied to a running workload. |
| `warmup` | load generator | Untimed load before the window (load tests, [LOAD_SERIES.md](LOAD_SERIES.md)). **Refused (409 `target_not_running`) until the target has started.** |
| `collect`, `progress`, `artifact` | | Recorded only. |
| `heartbeat` | any participant | Liveness during long phases (§7); each needs its own `command_id`. Not used for the clock relation. Refused once the attempt has concluded. |
| `stop` | target | Ends the measured window (without a load generator). Refused before `start` (422 `stop_before_start`), and **refused (409 `load_still_applied`) while a started load generator has not stopped**. |
| `stop` | load generator | Ends the load period, which is then the measured window. |
| `complete` | target / load generator | Refused before `start`. Concludes the attempt **only when every participant has completed**. |
| `finalize` (measurement upload) | collector | Completes the collector; the result is computed here (§5). |
| `fail` | any participant | Fails the attempt; the run fails and its reservation is released. |

- **Duplicates:** a report with an already-seen `command_id` (per attempt and role) is acknowledged (`duplicate: true`) and changes nothing.
- **Late reports:** once the attempt has concluded, any other report is refused (409 `attempt_concluded`). Re-reporting an operation the role already recorded is idempotent, except `heartbeat`, which is always refused so the agent stops sending.
- **Not yet ready:** agents retry `start` on `participants_not_ready` / `collector_not_acquiring` until a readiness timeout (default 60 s; `vf-agent --ready-timeout`).
- **Command IDs:** the Rust agent stamps every report with `source_utc`, the previous round-trip time, and the stable command id `<role>:<operation>` (`<role>:heartbeat:<n>` for heartbeats).
- **Ordering with a load generator:** collector acquiring → target running → load applied → load stopped → target stopped. Every refusal in this chain is a "not yet" the agent retries.

## 3. Clock relation

From a participant's acknowledgement:

- `offset_s = received_at − source_utc`, an estimate of the control-plane clock minus the participant's clock.
- The one-way network delay is unknown, but it lies within one round trip. So the uncertainty is the smallest round-trip time the participant reports (`rtt_s`) on its lifecycle reports, or **unknown**, never assumed zero. Heartbeat round trips are excluded: they would shrink the bound without improving the acknowledgement's placement.

Each participant's offset and uncertainty are retained with the run (`GET /api/projects/:pid/runs/:id/coordination`, and the run page's Coordination card).

## 4. Measured window

The window is the **target's own** `start` and `stop` timestamps, mapped onto the control-plane clock with the target's offset. Its uncertainty is the target's clock uncertainty.

**With a load generator**, the window is the **load period** instead: the load generator's own `start` and `stop`, mapped with its offset and carrying its clock uncertainty. The gating rules in §2 put the load period inside the target's run, and inside acquisition. The window reports which role defined it (`defined_by`).

Without a target or load generator (a collector-only run), the collector's own acquisition window is used, as before.

## 5. Result: what coordination caps

At the collector's `finalize`, `Coordination#verdict` combines with the collector's own acquisition verdict, and the result is never better than either. Analysis 0.3.0 then **integrates only inside the window** (`window_offsets`, mapped onto the collector's stream clock), interpolating a boundary sample at each window edge between the readings on either side, unless the edge falls in a gap.

| Condition | Cap | Flag |
| --- | --- | --- |
| A participant reported `fail` | `failed`, no energy | `participant_failed` |
| A participant never acknowledged | `failed`, no energy | `participant_not_acknowledged` |
| The window role (target, or load generator when present) has not stopped (or not started) when the collector finalizes | `partial` | `window_incomplete` |
| The collector's or target's clock relation is unknown (no round-trip time) | `partial` | `clock_unaligned` |
| The window reaches outside the collector's samples | `partial` (coverage < 1) | — |

The window is mapped onto the collector's clock as:

```
start_on_stream = (target_start_source + target_offset) − (collector_t0 + collector_offset)
```

The result's `window` is reported on the collector's clock, because its `t0` is the collector stream's origin.

**Stream origin:** a collector stream's `t0_utc` is when acquisition **started**, with microseconds. Software sources record it in `acquire()`; the INA260 transport records it at `begin()`.

## 6. Verified end to end

On one Linux host, two `vf-agent` processes acted as two hosts:
- a collector measuring real RAPL energy for 8 s, and
- a target running a 3 s busy workload once the collector was acquiring.

Results:
- Clock offsets were about 56 ms and 63 ms (HTTP latency), with similar uncertainties.
- The window was 3.085 s (± 51 ms), starting 0.12 s into the capture.
- The result was `valid`, 23.47 J over exactly that window: 7.61 W, one busy core above about 3 W idle.

The first attempt at this exposed that software sources stamped `t0` when the bundle was built, after acquisition. The window then fell before the stream, and the result was (honestly) `failed`. That is fixed.

## 7. Watchdog: silent participants, teardown, and quarantine

Agents report at lifecycle points, not continuously, so silence is judged against deadlines derived from the run. `CoordinationWatchdog` (`apps/control_plane/app/services/coordination_watchdog.rb`) runs every 30 s as the recurring `CoordinationWatchdogJob` in `config/recurring.yml`, so the `bin/jobs` worker must be running. It only touches attempts driven by agent grants; one-click runs are executed by the worker itself.

| Condition | Reason recorded |
| --- | --- |
| The attempt's lease expired | `lease_expired` |
| A pending attempt is older than the ready timeout (`VERDEFLOW_WATCHDOG_READY_TIMEOUT_S`, default 600 s) | `participants_never_started` |
| A participant that sends heartbeats, and has not completed, has no report for the heartbeat timeout (`VERDEFLOW_WATCHDOG_HEARTBEAT_TIMEOUT_S`, default 30 s). Only that participant is named as silent. | `heartbeat_missed` |
| A running attempt has no participant report for its measurement window plus the grace period (`VERDEFLOW_WATCHDOG_GRACE_S`, default 120 s); this covers agents that send no heartbeats | `participant_silent` |

**Recovery.** The watchdog:
1. fails the attempt and revokes its grants;
2. concludes the run as `failed`;
3. records a `control` participant event (`watchdog_fail`, with the reason, the silent roles, and any quarantined channels);
4. audits it as `watchdog:fail`.

Late reports from the silent agents are then refused (403 `grant_revoked`).

**Teardown versus quarantine.** If nothing was acquiring, the reservation is released and the channel freed. If a collector **started acquiring but never finalized**, or the lease expired, cleanup is uncertain: the device may still be acquiring or be in an odd state. The reservation is then quarantined, which releases its claims so they never block, and its channels become `quarantined`. Nothing can reserve them until a lab operator checks them and moves them back on the Devices page (quarantined → maintenance → available).

**Lease reconciler.** The watchdog first runs `Resources::LeaseReconciler`, which existed but was never scheduled. It now quarantines only when the reservation is still active. An expired lease of a reservation that was already released (a cleanly concluded run) is closed with `recovery_outcome: released`. Without that, every finished run's lease would have quarantined its channel once it expired.

**Verified live** with the dev worker and a 5 s grace:
- A coordinated run on a drill channel went silent after both participants started, and the scheduled watchdog failed it about 40 s later.
- It recorded `participant_silent` with both roles silent, and quarantined the drill channel.
- The three stale leases from earlier, cleanly finished runs were closed as `released`; `package-0` and `cpu-util-main` stayed available.

**Heartbeats, verified live:** three `vf-agent` processes (collector on real RAPL, target, load generator) with a 2 s heartbeat interval. The target was killed 4 s into its workload. The watchdog failed the attempt with `heartbeat_missed`, naming only the target, about 50 s later; that is within the 30 s timeout plus one 30 s check. Window plus grace would have taken 128 s. The collector had finalized, so the channel stayed available.

## 8. Load generator, verified live

The same three agents, without a kill: the collector started acquiring, the target started, then the load generator applied 3 s of load and stopped; the target's `stop` waited for it.
- The window was the load period: 3.095 s ± 43 ms, `defined_by: load_generator`.
- The result was `valid`, 25.45 J over that window, and the attempt succeeded once all three had completed.

**Real HTTP load:** with `--load-url`, the load generator sends real GET requests for its phase. Its `complete` carries a load summary as `detail` (requests, errors, throughput, latency percentiles), which the coordination summary exposes as `load`. Without `--load-url`, the phase is an idle baseline.

## 9. Not yet

- **Load shapes:** only closed-loop GETs for now; open-loop target rates (`rps`), other methods and bodies, and a target-side agent that starts and stops the service are follow-ups (#26).
- **Sub-millisecond claims:** out of scope (#13). Uncertainty is reported, not reduced.
