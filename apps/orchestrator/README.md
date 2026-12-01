# VerdeFlow local orchestrator

Runs one simulated experiment end to end: a local command that executes a
manifest through **preparation → warmup → measurement → cooldown → teardown**,
coordinating the [collector](../collector/README.md), a sandboxed workload, and
the [analysis worker](../analysis/README.md), and emitting a run record
([`run_record.schema.json`](../../schemas/v0.1/run_record.schema.json)).

This is the simulated integration of the pipeline; physical synchronization
across separate hosts is out of scope.

## Isolation

The workload runs under an explicit `IsolationPolicy` with CPU, memory,
filesystem, network, and time limits. Access is deny-by-default: the workload may
reach only its declared target, and the controller and meter interfaces are
**never** reachable. A denied access fails the workload (and the run) rather than
escaping the sandbox.

## Honest outcomes

- Every result is `measurement_class: simulated`; the run record is tagged
  `simulated_run`.
- A participant failure (collector disconnect, workload policy violation) yields
  a `failed` attempt with a `partial`/`failed` measurement and **retained raw
  evidence** — never a successful result.
- Repeated runs preserve distinct repetition identities; a retry is a new attempt
  on the same run.

## Usage

```sh
verdeflow-orchestrate path/to/manifest.json [--repetition-index N] [--attempt-sequence N] [--fault disconnect]
```

Prints the run record (with the measurement result, per-role environments, and
retained acquisition evidence) to stdout and a one-line summary to stderr.

## Development

The orchestrator reuses the sibling `verdeflow-collector` and
`verdeflow-analysis` packages. In a shared virtualenv:

```sh
pip install -e apps/collector -e apps/analysis -e "apps/orchestrator[test]"
pytest apps/orchestrator
```

Tests validate the emitted run record against `run_record.schema.json`, exercise
isolation denial, and confirm a clean 10 W × window run analyzes to the expected
joules while a disconnect fails the run with evidence retained.
