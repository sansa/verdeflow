# VerdeFlow energy analysis

The analysis worker turns a sealed canonical sample stream into a versioned,
provenance-bearing energy result. It implements the derivation and quality rules
of the [measurement protocol v0.1](../../doc/protocol/MEASUREMENT_PROTOCOL.md):
reads [`canonical_sample.schema.json`](../../schemas/v0.1/canonical_sample.schema.json),
writes [`result.schema.json`](../../schemas/v0.1/result.schema.json).

This is a separate Python component so it can run isolated from the control
plane (security architecture: analysis runs in an unprivileged container with
read-only inputs and resource limits).

## What it does

- **Derivation** (`energy.py`): trapezoidal integration over the *actual*
  timestamps (never assuming uniform spacing); `p = v·i` for raw current+voltage;
  bounded deltas with reset/wrap detection for energy counters. An energy counter
  is never integrated as if it were power.
- **Classification** (`analyze.py`): `valid` / `partial` / `failed`. Missing
  coverage, a non-monotonic (unusable) clock, or too few samples never produce a
  fabricated energy; coverage is computed against the intended measurement window
  and unknown coverage is never reported as full.
- **Provenance**: each result records the analysis method and version, input
  artifact digests, time window, units (joules / watts), integration method, and
  the capability descriptor. `output_digest` content-addresses the result, so a
  recomputation under a new analysis version is a distinct artifact, never an
  overwrite of a prior version.

## Usage

```sh
verdeflow-analyze path/to/canonical_samples.json \
  --run-id <run> --attempt-id <attempt> --window-s <intended_window_seconds>
```

Inputs are opened read-only and size-bounded, and the sample document is parsed
as data only — artifact content is never executed. CPU, memory, and network
limits are enforced by the container the worker runs in.

## Development

```sh
python3 -m venv .venv && . .venv/bin/activate
pip install -e ".[test]"
pytest
```

Tests reproduce the protocol's worked traces from `schemas/v0.1/examples/`
(valid hardware raw I·V → 30 J, software power estimate → 20 J, partial → 40 J at
0.5 coverage, collector dropout → no energy) and validate every output against
`result.schema.json`, plus constant-power, irregular-spacing, missing-coverage,
and invalid-clock fixtures.
