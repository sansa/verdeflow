# Manifest and instrument model

**Status:** Proposed design. It frames the measurement protocol ([#3](https://github.com/sansa/verdeflow/issues/3)), the portable manifest and run schemas ([#4](https://github.com/sansa/verdeflow/issues/4)), the host instrument and channel registry ([#22](https://github.com/sansa/verdeflow/issues/22)), and the collector adapter contract ([#33](https://github.com/sansa/verdeflow/issues/33)). It reconciles with the already-implemented persistence in [`EXPERIMENT_PERSISTENCE.md`](EXPERIMENT_PERSISTENCE.md). This document states the architecture; the concrete JSON Schemas, numeric rules, and fixtures are delivered by the issues above. See [Project status](../PROJECT_STATUS.md) for current state.

## The problem

VerdeFlow must satisfy two requirements that pull in opposite directions.

1. **Reproducibility requires a stable, hashable contract.** A manifest is the immutable statement of what was requested. Its identity is a digest of a canonicalized document (RFC 8785, already implemented). Reproduction, recompute, and provenance all depend on that contract not drifting.
2. **Measurement is heterogeneous and must stay pluggable.** Instruments differ in what they observe (raw current and voltage, power only, or an accumulating energy counter), in native sample rate, clock source, measurement boundary, and native file format. A software estimator (for example RAPL or PowerJoular) and an external hardware meter (for example an Otii Arc, a bench DMM, or a Raspberry Pi PMIC) produce fundamentally different evidence with different trust. Workloads vary too. None of this may be hardcoded into the control plane or the analysis pipeline.

A single flat manifest schema would force every instrument into core and break on the next meter. An untyped blob would be pluggable but unvalidatable, and could silently accept a nonsense or unsafe configuration. The design below resolves the tension instead of choosing a side: the parts that must be stable are stable, and the parts that must vary are typed plugin extensions validated at their own boundary.

## Three schemas, not one

Most of the heterogeneity pain comes from conflating three different things into "the manifest." They are separate schemas with separate owners and separate stability guarantees.

| Schema | Describes | Shape | Primary consumer |
| --- | --- | --- | --- |
| **Manifest** | The *requested* experiment | Stable spine + typed, plugin-owned payloads (the payloads vary) | Submission and validation |
| **Canonical sample** | *Normalized observations* from any instrument | **Fixed and instrument-independent**: `(timestamp, channel, quantity, value, unit, quality)` | Analysis and recompute |
| **Result** | *Derived* energy and verdict | **Fixed**: joules, boundary, `measurement_class`, quality flags, provenance | UI, export, regression |

The single most important consequence: **analysis never reads an instrument-specific shape.** Every adapter normalizes its native output into the one canonical sample schema, so energy computation, quality classification, and regression are written once, against a fixed shape, for all instruments present and future. Instrument variety becomes an adapter concern, not a core concern.

## Manifest structure: a stable spine with typed plugin payloads

The manifest is an **envelope**. Core owns and strictly versions the **spine**: the fields every experiment has regardless of instrument or workload. Plugins own and independently version their **payloads**: the instrument-specific and workload-specific configuration blocks, carried as a discriminated union keyed by `kind`.

```jsonc
{
  "schema_version": "0.1.0",             // spine version — core-owned
  "canonicalization": "rfc8785",
  "plan_id": "…", "revision": 3,         // stable identity (see EXPERIMENT_PERSISTENCE.md)

  "source":  { … },                      // spine: exact code/build identity
  "build":   { … },
  "repetitions": 30,
  "analysis_plan_ref": "energy-v0.1",    // spine: pins the analysis contract

  "workload": {                          // typed plugin payload (discriminated union)
    "kind": "http-load",
    "schema_version": "0.3.0",
    "config": { … }                      // validated by the http-load@0.3.0 schema
  },

  "measurement": {
    "instrument": {
      "kind": "otii-arc",                // discriminator → selects the payload schema
      "schema_version": "1.2.0",         // plugin-owned payload version
      "resource_id": "reg:channel/ab12", // references a COMMISSIONED registry entry, not free text
      "config": { "range": "auto", "sample_rate_hz": 1000 }  // validated by otii-arc@1.2.0
    }
  }
}
```

Core validates the **envelope**: `kind` is a registered plugin, `schema_version` is a known version of that plugin, `resource_id` resolves to a commissioned entry the submitter is authorized to use. Core validates `config` by **delegating to the named plugin's own registered JSON Schema**. Core never needs to understand an instrument's internals. Adding a meter is adding a `kind` and its payload schema and adapter; it is not a change to core.

This is how the manifest remains JSONB-flexible yet strictly validated rather than "schemaless." See [Validation and the registry](#validation-and-the-instrumentplugin-registry).

## Capability descriptors: dispatch on capability, never on identity

Core and the analysis pipeline must never branch on `kind == "otii-arc"`. They branch on **declared capabilities**. When an instrument channel is commissioned into the registry ([#22](https://github.com/sansa/verdeflow/issues/22)) it carries a capability descriptor:

```jsonc
{
  "measurement_class": "hardware_measured",   // vs "software_estimated"
  "observable": "raw_current_voltage",        // vs "power" | "energy_counter"
  "boundary": "dc_rail",                       // vs "ac_wall" | "component_rapl" | "process_estimate"
  "native_rate_hz": 1000,
  "clock": { "source": "device_monotonic", "alignable": true },
  "channels": [ … ],
  "units": { "current": "A", "voltage": "V" }
}
```

The capability vocabulary is defined by the measurement protocol ([#3](https://github.com/sansa/verdeflow/issues/3)). Everything downstream reads capabilities plus the protocol, not instrument names:

- **Energy derivation** dispatches on `observable`: integrate `I·V` for `raw_current_voltage`, integrate `P` for `power`, take deltas for `energy_counter`.
- **Validity** depends on `measurement_class`: a `software_estimated` result is never reported as physical evidence, and this class travels with the data into the result and every export.
- **Clock alignment, coverage, and quality flags** are decided from the descriptor (`clock.alignable`, `native_rate_hz`) and the protocol, not special cases.

## How the heterogeneity cases resolve

| Case | What differs | How it is handled |
| --- | --- | --- |
| Software estimator vs hardware meter | `measurement_class` (`software_estimated` vs `hardware_measured`) | Same run record can hold either; the class is carried into the result and export so an estimate can never masquerade as physical evidence. |
| Two different hardware meters | `observable`, `boundary`, `native_rate_hz` (e.g. Otii raw I+V, DC rail, 1 kHz vs AC wall meter, power-only, 1 Hz) | Both `hardware_measured`; energy derivation dispatches on `observable`; no meter is special-cased. |
| Divergent native file formats | Otii binary vs DMM CSV vs RAPL counters | The adapter normalizes native output into the fixed canonical sample schema; the native file is retained sealed for provenance. Analysis reads only canonical. |
| Different clock sources | device monotonic vs host UTC vs NTP-disciplined | Recorded in `clock.source`; alignment only attempted when `clock.alignable`; otherwise flagged, never silently assumed aligned. |

## Normalization and artifact sealing

Each run retains **two** artifact tiers:

1. The **original native file** from the instrument, sealed after complete upload with size and digest verification (the sealing rules live in [`SECURITY_ARCHITECTURE.md`](../SECURITY_ARCHITECTURE.md) and [#29](https://github.com/sansa/verdeflow/issues/29)). This is the raw evidence of record and is never replaced by a downsampled preview.
2. The **normalized canonical samples** (Parquet) produced by the adapter to the fixed canonical sample schema. This is what analysis consumes.

Both are hashed and referenced by the run record. Provenance links the canonical samples back to the native file and the adapter version that produced them, so a normalization can be re-derived and audited.

## Validation and the instrument/plugin registry

The current `Experiments::Manifest` stores the document as JSONB with a recorded `schema_version` "without guessing the final fields." That is **schema deferred, not schema abandoned.** This design makes it enforced through two layers, gated at submission so no invalid manifest is ever accepted or hashed:

1. **Spine validation** — the envelope and spine fields validate against the versioned manifest schema ([#4](https://github.com/sansa/verdeflow/issues/4)).
2. **Payload validation** — for each `{kind, schema_version}` block, core looks the plugin up in the **registry** and validates `config` against that plugin's registered JSON Schema. Unknown `kind`, unknown `schema_version`, or an uncommissioned `resource_id` is rejected (deny by default).

The registry ([#22](https://github.com/sansa/verdeflow/issues/22)) is itself versioned. Instruments and channels are **commissioned** into it with their capability descriptors; manifests reference commissioned resources by ID and never supply arbitrary electrical settings — the same rule the security architecture requires for lab safety. Storing the manifest as JSONB is retained for flexibility and queryability; the guarantee is that writes pass both validation layers first.

## Versioning and reproducibility

- The **spine** uses semantic versioning with documented compatibility rules (additive change is a minor bump; a breaking change is a major bump). `schema_version` is already recorded.
- **Each plugin payload versions independently.** A manifest pins exact plugin versions (`otii-arc@1.2.0`), so an old manifest re-validates against the precise schema it was written against — required for recompute and reproducibility bundles ([#32](https://github.com/sansa/verdeflow/issues/32)).
- The **registry retains historical capability descriptors.** A months-old run is re-interpreted with the capabilities that were true at measurement time, not today's.
- The **canonical sample schema and result schema** are versioned and pinned in each result, alongside the analysis image digest, so a recompute is bit-for-bit attributable.

## Validation discipline: prove the model against two shapes before freezing

An abstraction validated against one instrument leaks when the second arrives. The manifest and capability model must therefore be designed and exercised against at least two deliberately different shapes **before** the contract is frozen and before adapters are built in bulk:

1. the **simulated** collector ([#27](https://github.com/sansa/verdeflow/issues/27)) — deterministic baseline;
2. a **software estimator** — `software_estimated`, `power`, low rate;
3. the **first DC hardware meter** ([#34](https://github.com/sansa/verdeflow/issues/34)) — `hardware_measured`, `raw_current_voltage`, high rate.

If one manifest envelope, one canonical sample schema, and one capability model cleanly span cases 2 and 3, the design holds. If they do not, the leak is found on paper, before it is multiplied across adapters.

## Relationship to existing records

This design is additive to [`EXPERIMENT_PERSISTENCE.md`](EXPERIMENT_PERSISTENCE.md). The `Experiments::Manifest` row, its JSONB document, `content_sha256`, `canonicalization`, `schema_version`, revision, and immutability-on-acceptance remain exactly as implemented. This document specifies the **internal structure** of that JSONB document and the **validation** applied before a draft is accepted. The accepted-manifest immutability rule means the structure defined here, once accepted, is frozen with the rest of the manifest.

## Mapping to issues and sequencing

| Issue | What this design requires it to contain |
| --- | --- |
| [#3](https://github.com/sansa/verdeflow/issues/3) measurement protocol | The capability vocabulary (`measurement_class`, `observable`, `boundary`, `clock`), the **canonical sample schema**, and result/quality semantics. |
| [#4](https://github.com/sansa/verdeflow/issues/4) manifest and run schemas | The **spine schema** plus the **envelope / discriminated-union mechanism** and the per-plugin schema contract; reconcile with the existing JSONB/`content_sha256` design. |
| [#22](https://github.com/sansa/verdeflow/issues/22) instrument registry | Commissioned instruments/channels carrying **capability descriptors**, versioned, referenced by `resource_id`. |
| [#33](https://github.com/sansa/verdeflow/issues/33) collector adapter contract | The **native → canonical** normalization contract and conformance fixtures every adapter must pass. |

**Sequencing gate:** #3 and #4 must jointly specify the envelope mechanism, the capability descriptor, and the canonical sample schema — exercised against a software estimator and a hardware meter — before any adapter ([#27](https://github.com/sansa/verdeflow/issues/27), [#34](https://github.com/sansa/verdeflow/issues/34)) or submission API ([#21](https://github.com/sansa/verdeflow/issues/21)) implementation begins.

## Open questions

- Exact canonical sample schema columns and how multi-channel, multi-instrument simultaneous acquisition is represented (one normalized stream per channel vs a wide table).
- Whether workload payloads reuse the same registry/capability mechanism as instruments or a lighter scheme, given workloads are not commissioned lab resources.
- Compatibility policy when a plugin payload schema has a breaking change but older accepted manifests must still recompute — retain every historical plugin schema version vs a migration shim.
- Where the plugin registry's schemas physically live (in-repo under `schemas/` vs a database-backed registry) and how third-party adapters register.

## References

- [`EXPERIMENT_PERSISTENCE.md`](EXPERIMENT_PERSISTENCE.md) — versioned manifests, runs, attempts, and the accepted-manifest immutability rule.
- [`SECURITY_ARCHITECTURE.md`](../SECURITY_ARCHITECTURE.md) — artifact sealing, commissioned resources, and lab-safety constraints on configuration.
- [RFC 8785](https://www.rfc-editor.org/rfc/rfc8785.html) — JSON Canonicalization Scheme, the basis of manifest identity.
