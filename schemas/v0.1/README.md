# VerdeFlow schemas v0.1

Machine-readable schemas for the [measurement protocol v0.1](../../doc/protocol/MEASUREMENT_PROTOCOL.md) and the [manifest and instrument model](../../doc/design/MANIFEST_AND_INSTRUMENT_MODEL.md). JSON Schema draft 2020-12. These are versioned by directory: `v0.1` is the first proposed contract and is **not yet stable**.

## Measurement contract (issue #3)

| Schema | Purpose |
| --- | --- |
| `capability_descriptor.schema.json` | What an instrument channel declares when commissioned; core/analysis dispatch on it (used by registry #22). |
| `canonical_sample.schema.json` | Instrument-independent normalized sample stream every adapter emits and all analysis reads (used by adapters #33). |
| `result.schema.json` | Derived energy result with class, quality, coverage, and provenance. |

## Manifest and run records (issue #4)

| Schema | Purpose |
| --- | --- |
| `manifest.schema.json` | The requested experiment: stable spine plus the **envelope** of each typed plugin payload (`kind`, `schema_version`, `config`). Internal structure of the `Experiments::Manifest` JSONB document. |
| `environment.schema.json` | Observed per-host/role environment fingerprint captured at run time (device, OS, arch, runtime versions, energy-relevant conditions) for exact-environment reproduction. Every fact carries provenance `measured`/`declared`/`unknown`. |
| `run_record.schema.json` | The actual execution evidence for one attempt: references the accepted manifest by identity (never rewrites it), keeps workload and measurement outcomes separate, carries the per-role `environments[]`, measurement results, and sealed artifact digests. |
| `plugins/*.schema.json` | Plugin-owned payload schemas that validate a block's `config` (second validation layer). Each declares `x-plugin: {slot, kind, schema_version}`. |
| `manifest.schema.json` → `target` | Optional run-spec for the software under test: pinned OCI `image_ref`, command/args, env, ports, `readiness` probe, `limits`, stop. See [`WORKLOAD_EXECUTION.md`](../../doc/design/WORKLOAD_EXECUTION.md). |

### Two-layer validation

A manifest is validated in two layers, enforced by the control plane on **create, update, and accept** (`ManifestValidator`, #105; 422 `invalid_manifest` with `[{path, message}]`). It is also checked by `validate_contract.py`.

1. **Spine/envelope:** the document validates against `manifest.schema.json`. For v0.1 it uses a **light spine**: only `schema_version` and `measurement` are required, so software-estimator runs (no workload) validate. Every other spine field is validated when present, and unknown top-level fields are rejected. Each `workload` and `measurement.instruments[]` block must be a well-formed envelope `{kind, schema_version, config}`; an instrument's `resource_id` is optional (required in practice for hardware and agent runs). `plan_id` and `revision`, when present, must match the manifest record; `canonicalization`, when present, is `rfc8785`.
2. **Payload:** each block's `config` validates against the plugin schema registered for its `(slot, kind, schema_version)` under `plugins/`. An **unknown kind or version is rejected**, so core never has to understand a plugin's internals, and adding an instrument means adding a `kind` and its payload schema, not changing core.

Registered instrument plugins:
- `rapl` 1.0.0 (`domain`/`interval_ms`, kept for old manifests) and **1.1.0** (`zone_path`/`channel_id`/`wrap_modulus`, as implemented);
- `utilization_tdp` 1.0.0, `codecarbon` 1.0.0, `simulated` 1.0.0;
- `ina260` 1.0.0, `otii_arc` 1.0.0;
- `pi5_pmic` 1.0.0 (Raspberry Pi 5 on-board PMIC rail sensors: hardware_measured, power, dc_rail) and `powerjoular` 1.0.0 (PowerJoular's CSV: software_estimated, power, other).

Registered workload plugins: `http_load` 1.0.0 (a single URL, kept for old manifests), 1.1.0, and **1.2.0** (1.1.0 plus an optional `rate_rps` for a fixed request rate). 1.1.0 is a request mix: `target_url` (http only), `requests[]` (each with `name`, `method`, `path`, JSON `body`, `headers`, `weight`), `concurrency`, and `timeout_s`. With 1.1.0 the manifest also uses `method.warmup_s`, `method.measurement_window_s` (the load period), `method.baseline: "idle"`, `repetitions`, and `ordering`. See [`doc/protocol/LOAD_SERIES.md`](../../doc/protocol/LOAD_SERIES.md).

## Meter adapters (issue #33)

| Schema | Purpose |
| --- | --- |
| `plugins/instrument.ina260-1.0.0.schema.json` | Manifest settings for a TI INA260 (acquisition settings only; bus, address, wiring, and calibration belong to the commissioned instrument). |
| `native/ina260_recording-1.0.0.schema.json` | The INA260 native recording: the raw evidence of record an adapter seals (register values, host timestamps, identity, LSBs, settings, calibration, read errors). |

`result.schema.json` gained an optional `acquisition` block (minor, additive): the collector's verdict, which the measurement outcome never exceeds. See [`METER_ADAPTER_CONTRACT.md`](../../doc/protocol/METER_ADAPTER_CONTRACT.md).

## Versioning and compatibility

- **Directory = contract version.** `v0.1` is a whole-contract snapshot. A breaking change to the spine, canonical sample, result, manifest, environment, or run-record schemas lands under a new directory (`v0.2`, …); `v0.1` documents remain valid against `v0.1` schemas forever (reproducibility).
- **Spine semver.** Each schema's `schema_version` uses `MAJOR.MINOR.PATCH`. Additive, optional fields are a **minor** bump and remain backward compatible. Removing/renaming a field, tightening a constraint, or changing an enum meaning is a **major** bump and moves to a new contract directory.
- **Plugin payloads version independently.** A manifest pins each plugin's exact `schema_version`, so an old manifest re-validates against the precise plugin schema it was written for. Plugin schemas are retained across versions; a new plugin version is a new file (`<slot>.<kind>-<version>.schema.json`).
- **Capability descriptors are retained historically** by the registry so an old run is interpreted with the capabilities true at measurement time.

## Examples

`examples/` holds worked documents. Files whose name contains `invalid` are expected to be rejected.

Protocol traces (issue #3) — each is a pair (`*.samples.json` → `canonical_sample`, `*.result.json` → `result`):

| Trace | Class / observable | Outcome |
| --- | --- | --- |
| `valid_hw_raw_iv` | hardware_measured / raw_current_voltage | valid — 30 J over 4 s from ∫v·i |
| `valid_sw_power_estimate` | software_estimated / power | valid estimate — 20 J over 2 s |
| `partial_missing_samples` | hardware_measured / power | partial — coverage 0.5, suspect span |
| `failed_collector_dropout` | hardware_measured / raw_current_voltage | failed — no energy reported |

Manifest and run records (issue #4):

| Document | Expectation |
| --- | --- |
| `manifest_valid_hw.json` | valid — http_load workload + otii_arc (hardware raw I·V) instrument |
| `manifest_valid_http_load_profile.json` | valid: a per-request profile at a fixed 500 req/s (`http_load` 1.2.0, `method.profile: per_request`) |
| `manifest_valid_http_load_series.json` | valid: a coordinated PetClinic-style load series (mix with a POST body, idle baseline, 3 repetitions) |
| `manifest_invalid_http_load_https.json` | rejected: `https://` target (the agent has no TLS client) |
| `manifest_valid_estimator_light.json` | valid — light spine: rapl 1.1.0, no workload or resource_id |
| `manifest_invalid_rapl_zone_path.json` | rejected — rapl `zone_path` outside powercap |
| `manifest_invalid_unknown_field.json` | rejected — unknown top-level field |
| `manifest_valid_ina260.json` | valid — ina260 (hardware raw I·V at a DC rail) instrument |
| `manifest_invalid_ina260_device_setting.json` | rejected — a manifest may not set the INA260's I2C address |
| `manifest_valid_sw.json` | valid — http_load workload + rapl (software power) instrument |
| `manifest_invalid_unknown_instrument.json` | rejected — unregistered instrument `kind` |
| `run_record_example.json` | valid — full attempt with per-role `environments[]` (Pi 5 target + collector host) and an embedded result |

## Validating locally

With Python and `jsonschema` installed (`pip install jsonschema`):

```sh
python schemas/v0.1/validate_examples.py    # protocol traces (#3)
python schemas/v0.1/validate_contract.py    # manifests + run records + two-layer plugin validation (#4)
```

Both resolve cross-schema `$ref`s via a local registry and exit non-zero on unexpected results.
