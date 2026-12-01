# Cross-host coordination v1.0.0

**Status:** first slice of [#13](https://github.com/sansa/verdeflow/issues/13) / [#36](https://github.com/sansa/verdeflow/issues/36). This describes how the participants of one attempt, on separate hosts, coordinate so that the measured window is defined by evidence and an incomplete physical run can never yield a valid result. The participants are the target (runs the workload), the collector (acquires energy), and optionally a load generator. Each holds its own attempt grant (#62) over the run's lease (#24).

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
| `collect`, `progress`, `artifact` | | Heartbeats; recorded only. |
| `stop` | target | Ends the measured window. Refused before `start` (422 `stop_before_start`). |
| `complete` | target / load generator | Refused before `start`. Concludes the attempt **only when every participant has completed**. |
| `finalize` (measurement upload) | collector | Completes the collector; the result is computed here (§5). |
| `fail` | any participant | Fails the attempt; the run fails and its reservation is released. |

- **Duplicates:** a report with an already-seen `command_id` (per attempt and role) is acknowledged (`duplicate: true`) and changes nothing.
- **Late reports:** once the attempt has concluded, any other report is refused (409 `attempt_concluded`). Re-reporting an operation the role already recorded is idempotent.
- **Not yet ready:** agents retry `start` on `participants_not_ready` / `collector_not_acquiring` until a readiness timeout (default 60 s; `vf-agent --ready-timeout`).
- **Command IDs:** the Rust agent stamps every report with `source_utc`, the previous round-trip time, and the stable command id `<role>:<operation>`.

## 3. Clock relation

From a participant's acknowledgement:

- `offset_s = received_at − source_utc`, an estimate of the control-plane clock minus the participant's clock.
- The one-way network delay is unknown, but it lies within one round trip. So the uncertainty is the smallest round-trip time the participant reports (`rtt_s`), or **unknown**, never assumed zero.

Each participant's offset and uncertainty are retained with the run (`GET /api/projects/:pid/runs/:id/coordination`, and the run page's Coordination card).

## 4. Measured window

The window is the **target's own** `start` and `stop` timestamps, mapped onto the control-plane clock with the target's offset. Its uncertainty is the target's clock uncertainty. Without a target participant (a collector-only run), the collector's own acquisition window is used, as before.

## 5. Result: what coordination caps

At the collector's `finalize`, `Coordination#verdict` combines with the collector's own acquisition verdict, and the result is never better than either. Analysis 0.3.0 then **integrates only inside the window** (`window_offsets`, mapped onto the collector's stream clock), interpolating a boundary sample at each window edge between the readings on either side, unless the edge falls in a gap.

| Condition | Cap | Flag |
| --- | --- | --- |
| A participant reported `fail` | `failed`, no energy | `participant_failed` |
| A participant never acknowledged | `failed`, no energy | `participant_not_acknowledged` |
| The target has not stopped (or not started) when the collector finalizes | `partial` | `window_incomplete` |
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

## 7. Not yet (later slices of #36)

- **Watchdog:** a participant that goes silent is not yet detected. Planned: a recurring check fails attempts whose participants stop reporting, releases the reservation, and **quarantines** a channel whose cleanup is uncertain.
- **Load generator:** its start and stop are recorded, but it does not gate the window.
- **Sub-millisecond claims:** out of scope (#13). Uncertainty is reported, not reduced.
