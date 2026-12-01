# VerdeFlow measurement protocol v0.1

**Status:** Proposed v0.1 contract (issue [#3](https://github.com/sansa/verdeflow/issues/3)). This document defines the scientific contract every VerdeFlow run and result must obey: the capability vocabulary instruments declare, the canonical form observations are normalized to, how energy is derived, and what makes a measurement valid, partial, or invalid. It is the numeric and semantic foundation for the manifest and run schemas ([#4](https://github.com/sansa/verdeflow/issues/4)), the instrument registry ([#22](https://github.com/sansa/verdeflow/issues/22)), and the collector adapter contract ([#33](https://github.com/sansa/verdeflow/issues/33)).

It formalizes the requirements in [`VERDEFLOW_LAB_SPEC.md`](../research/VERDEFLOW_LAB_SPEC.md) §8–§11 and fits the architecture in [`MANIFEST_AND_INSTRUMENT_MODEL.md`](../design/MANIFEST_AND_INSTRUMENT_MODEL.md). Machine-readable schemas live in [`schemas/v0.1/`](../../schemas/v0.1/); worked traces are in [`schemas/v0.1/examples/`](../../schemas/v0.1/examples/).

## 1. What a measurement asserts, and what it does not

A VerdeFlow result reports the energy used by a declared load, at a declared boundary, over a declared time window, measured or estimated by a declared instrument, with explicit quality. A result asserts **only** what its boundary, class, and coverage support. It never asserts more.

Two outcomes are recorded **separately** and must never be collapsed:

- **Workload outcome** — did the software under test run and do its work (exit status, requests, errors).
- **Measurement outcome** — did acquisition produce a trustworthy energy figure (coverage, instrument health, clock integrity).

A completed workload with failed or missing acquisition is **not** a successful measurement. A host failure, an unplugged meter, an acquisition timeout, missing samples, failed ingestion, or unknown coverage yields a `failed` or `partial` measurement outcome, never a silent zero-energy success (lab spec LAB-COL-05, LAB-RUN-05, LAB-DATA-04).

## 2. Vocabulary

Every instrument channel declares these in its capability descriptor ([`capability_descriptor.schema.json`](../../schemas/v0.1/capability_descriptor.schema.json)); the control plane and analysis dispatch on them, never on instrument identity.

### 2.1 `measurement_class`

| Value | Meaning |
| --- | --- |
| `hardware_measured` | Energy derived from a physical instrument measuring current/voltage/power at a defined electrical boundary. |
| `software_estimated` | Energy derived from a software/model source (e.g. RAPL, PowerJoular, GPU telemetry, model-based estimate). |
| `simulated` | Replay or synthetic data for development and testing. |
| `imported` | Energy ingested from an external record not produced by this run. |

A `software_estimated`, `simulated`, or `imported` value **must never be presented as a commissioned physical measurement** (LAB-DATA-05). The class is carried into the result and every export.

### 2.2 `observable`

What the instrument natively produces. Energy derivation dispatches on this (§4).

| Value | Native quantity | Derivation |
| --- | --- | --- |
| `raw_current_voltage` | synchronized current and voltage | integrate instantaneous power `v·i` over time |
| `power` | instantaneous power (W) | integrate power over time |
| `energy_counter` | cumulative energy (J or Wh) | bounded delta with reset/wrap detection |

### 2.3 `boundary`

The physical or logical scope the energy covers (LAB-DATA-03). Boundaries answer different questions and are **not additive** — overlapping sources are never summed as disjoint components (§7).

`ac_wall` · `dc_rail` · `component_rapl` · `gpu_telemetry` · `process_estimate` · `other` (declared in free text).

### 2.4 `clock`

`source` is `device_monotonic`, `host_utc`, or `ntp_disciplined`; `alignable` states whether the stream can be aligned to the run's reference clock. Alignment is attempted only when `alignable` is true; otherwise the stream is flagged, never assumed aligned (LAB-DATA-04).

## 3. Units and time

- **Energy is stored in joules (J); power in watts (W).** Source units and the exact conversion are always recorded; a value in Wh or mA·V is converted with its factor retained (LAB-DATA-02).
- Each stream declares an absolute UTC start `t0` and carries sample times as offsets on the declared clock. Both a monotonic basis (for integration) and a UTC basis (for provenance and cross-host alignment) are recorded.
- **Sample timing is never assumed uniform.** Integration uses actual inter-sample intervals from the timestamps, not a nominal rate (LAB-DATA-04, calculation guidance).

## 4. Energy derivation

Analysis consumes the **canonical sample stream** ([`canonical_sample.schema.json`](../../schemas/v0.1/canonical_sample.schema.json)) — an instrument-independent normalization every adapter emits — never an instrument-native shape. Gross energy over the measurement window is derived by `observable`:

- **`raw_current_voltage`** — compute instantaneous power `p(t) = v(t)·i(t)` on aligned current and voltage, then integrate `p` over the window.
- **`power`** — integrate the power series over the window.
- **`energy_counter`** — sum bounded deltas between successive readings, detecting counter **resets** (delta < 0 beyond tolerance) and **wraps** (at a declared modulus). An energy counter is never integrated as though it were power (calculation guidance).

Integration uses the **trapezoidal rule over actual timestamps** in v0.1; the method name and version are recorded in the result (`derivation.method`). A result always retains the **gross** measured energy.

### 4.1 Idle baseline

Idle/baseline measurements are recorded as their own runs, never folded invisibly into a load result. A baseline-subtracted figure **retains the gross measurement** and names the baseline method and source run. Negative baseline-adjusted values are **not** silently clipped to zero; they are reported with a quality flag (LAB-DATA calculation guidance).

### 4.2 Workload-normalized metrics

Normalized metrics require a matching window and boundary and an explicit denominator (LAB-DATA-06). For example:

```
energy_per_successful_request_j = gross_energy_j / successful_requests
```

valid only when the energy and the request count share the same window and boundary. `successful_requests` is defined by the workload; the metric is reported **unavailable** (not zero, not infinity) when the denominator is zero. For AI/inference runs, joules-per-inference or per-token require the model/version or digest, precision, input/output sizes, batching, concurrency, and the matching successful-work count recorded alongside (LAB-DATA calculation guidance).

## 5. Quality, coverage, and validity

A result carries a `measurement_outcome` of `valid`, `partial`, or `failed`, plus quality evidence:

- **Coverage** — the fraction of the intended measurement window actually covered by trustworthy samples. Unknown coverage is recorded as unknown, **never as full** (LAB-DATA-04).
- **Per-sample quality** — each canonical sample carries `ok`, `interpolated`, `suspect`, or `clipped`. Missing spans are represented as coverage gaps, not as fabricated rows.
- **Validity thresholds** — v0.1 marks a result `partial` when coverage is below a declared threshold or any suspect span exists, and `failed` when acquisition did not start, the instrument was unhealthy, the clock was unusable, or coverage is unknown. The exact numeric coverage threshold is an [open decision](#9-open-decisions); until set, any coverage below 1.0 is `partial` and unknown coverage is `failed`.

## 6. Provenance

Every result records enough to be reproduced and audited (LAB-DATA-07, LAB-DATA-08): the source run and attempt IDs, the sealed raw artifact digest(s) and the normalized canonical artifact digest, the adapter and its version, the capability descriptor as it was at measurement time, the protocol version (`v0.1`), the canonical-sample and result schema versions, and the analysis method/version. Calculation methods are versioned; original results are preserved when methods or collectors change.

## 7. Boundaries are not additive

`ac_wall`, `dc_rail`, `component_rapl`, and `gpu_telemetry` measure overlapping or nested scopes. They are **not** summed into a single total as if disjoint (LAB-DATA-03). Multiple simultaneous boundaries on one run are stored as distinct measurement series, each with its own class, boundary, and provenance; the UI and exports keep them distinct. Agreement between, say, RAPL and wall-socket energy is never assumed, and correlation alone does not establish accuracy.

## 8. Worked traces

Four reference traces exercise the contract across both measurement classes; each pairs an input canonical sample stream with its expected result ([`schemas/v0.1/examples/`](../../schemas/v0.1/examples/)):

| Trace | Class / observable | Expected |
| --- | --- | --- |
| `valid_hw_raw_iv` | `hardware_measured` / `raw_current_voltage` | `valid`, full coverage, gross joules from ∫v·i |
| `valid_sw_power_estimate` | `software_estimated` / `power` | `valid` estimate, clearly classed as non-physical |
| `partial_missing_samples` | `hardware_measured` / `power` | `partial`, coverage < 1.0, suspect gap flagged |
| `failed_collector_dropout` | `hardware_measured` / `raw_current_voltage` | `failed`, acquisition lost, **no** energy reported |

The two valid traces deliberately span a power-only software estimate and a raw-I·V hardware measurement, proving the vocabulary and canonical schema hold across divergent instrument shapes before adapters are built in bulk (per the design doc's validation discipline).

## 9. Open decisions

These are genuine unknowns (lab spec §15); v0.1 states a safe default and defers the final value to commissioning rather than inventing it:

- The numeric **coverage threshold** separating `valid` from `partial`, and the suspect-span tolerance. v0.1 default: any coverage below 1.0 is `partial`; unknown coverage is `failed`.
- Counter **wrap modulus and reset tolerance** per instrument — declared in the capability descriptor once instruments are commissioned.
- Whether warmup exclusion and cooldown are part of the window definition here or in the manifest (#4); v0.1 treats the measurement window as explicitly marked and excludes warmup from it.
- Uncertainty quantification (instrument accuracy class → reported error bars) is deferred beyond v0.1; until then uncertainty is recorded as declared-or-unknown, never as zero.

## References

- [`VERDEFLOW_LAB_SPEC.md`](../research/VERDEFLOW_LAB_SPEC.md) — §8 collectors, §9 lifecycle, §10 results and research validity, §11 data model.
- [`MANIFEST_AND_INSTRUMENT_MODEL.md`](../design/MANIFEST_AND_INSTRUMENT_MODEL.md) — manifest/canonical-sample/result separation and capability dispatch.
- [`METER_ADAPTER_CONTRACT.md`](METER_ADAPTER_CONTRACT.md) — the native→canonical adapter contract (#33): lifecycle, identity, units, clock basis, calibration metadata, native evidence, failure signals, and how the acquisition verdict caps a result.
- [`EXPERIMENT_PERSISTENCE.md`](../design/EXPERIMENT_PERSISTENCE.md) — run/attempt records this protocol's outcomes attach to.
