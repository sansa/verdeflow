# VerdeFlow schemas v0.1

Machine-readable schemas for the [measurement protocol v0.1](../../doc/protocol/MEASUREMENT_PROTOCOL.md). JSON Schema draft 2020-12. These are versioned by directory: `v0.1` is the first proposed contract and is not yet stable.

| Schema | Purpose | Owner issue |
| --- | --- | --- |
| `capability_descriptor.schema.json` | What an instrument channel declares when commissioned; core/analysis dispatch on it. | #3 (used by registry #22) |
| `canonical_sample.schema.json` | Instrument-independent normalized sample stream every adapter emits and all analysis reads. | #3 (used by adapters #33) |
| `result.schema.json` | Derived energy result with class, quality, coverage, and provenance. | #3 |

The manifest spine and plugin-payload schemas are defined separately in issue #4.

## Examples

`examples/` holds the protocol's worked traces. Each trace is a pair: `*.samples.json` validates against `canonical_sample.schema.json`, and `*.result.json` validates against `result.schema.json`.

| Trace | Class / observable | Outcome |
| --- | --- | --- |
| `valid_hw_raw_iv` | hardware_measured / raw_current_voltage | valid — 30 J over 4 s from ∫v·i |
| `valid_sw_power_estimate` | software_estimated / power | valid estimate — 20 J over 2 s |
| `partial_missing_samples` | hardware_measured / power | partial — coverage 0.5, suspect span |
| `failed_collector_dropout` | hardware_measured / raw_current_voltage | failed — no energy reported |

## Validating locally

With Python and `jsonschema` installed (`pip install jsonschema`):

```sh
python schemas/v0.1/validate_examples.py
```

The script validates every example against the matching schema, resolving the
cross-schema `$ref` from `result` to `capability_descriptor`. It exits non-zero
on any failure.
