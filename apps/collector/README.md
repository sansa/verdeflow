# VerdeFlow simulated meter collector

Exercises the collector contract without physical hardware, producing controlled
canonical sample streams for development and tests. It is the reference
implementation of the collector lifecycle and a fault generator for the rest of
the pipeline.

## Lifecycle

`discover → validate → prepare → start → collect → stop → finalize`
(lab spec LAB-COL-02), enforced by a state machine — calling a step out of order
raises `CollectorError`. `discover()` returns a capability descriptor; `finalize()`
returns the raw readings, the normalized canonical sample stream
([`canonical_sample.schema.json`](../../schemas/v0.1/canonical_sample.schema.json)),
its digest, and the acquisition status.

## Honesty guarantees

- The stream is always `measurement_class: simulated`, so simulated data can
  never be mistaken for a commissioned physical measurement.
- Faults are reported, not hidden. `acquisition.outcome` is `success` / `partial`
  / `failed`, with `flags`, coverage, and `failure` metadata.
- **Raw output and failure metadata remain available even when the measurement
  is invalid** — a disconnect keeps the partial raw readings; a malformed reading
  is kept in `raw` but excluded from the canonical stream.

## Faults

`missing_samples` (coverage gap), `clock_drift` (monotonic but unreliable timing;
marks the stream unalignable), `disconnect` (aborts mid-acquisition, `failed`),
`malformed` (a garbage reading, flagged and excluded from canonical).

## Usage

```python
from verdeflow_collector import CollectorConfig, run_collection

bundle = run_collection(CollectorConfig(sample_rate_hz=1.0, duration_s=10.0, power_w=10.0))
bundle["canonical_samples"]  # feed to the energy analysis worker (apps/analysis)
```

## Software-estimator sources

Beyond the simulated collector, `sources.py` provides pluggable **host sources**,
each tagged with its `measurement_class` (the estimators `software_estimated`, so
they are never mistaken for physical measurements):

- **`RaplSource`** — reads the Intel RAPL energy counter
  (`/sys/class/powercap/intel-rapl:*/energy_uj`) as an `energy_counter`
  (Linux/Intel; the reader is injectable, so it is fixture-tested here and runs
  unchanged on a RAPL host).
- **`Pi5PmicSource`** (`pi5_pmic`) — Raspberry Pi 5 board power from the PMIC's
  on-board rail sensors (`vcgencmd pmic_read_adc`): the sum of V x A over the
  regulated DC rails, sampled at up to 10 Hz. Tagged `hardware_measured` (an
  uncalibrated on-board sensor; boundary `dc_rail`, excluding the 5 V input
  conversion); every rail's V and A is kept as the native evidence.
- **`PowerJoularSource`** (`powerjoular`) — PowerJoular's estimate from the CSV it
  writes once a second (`powerjoular -f`); on a Pi a CPU-utilization model
  (`software_estimated`, boundary `other`).
- **`UtilizationTdpSource`** — estimates power from live process CPU utilization
  (psutil) and a declared package TDP: `power = cores_used x (tdp / cores)`. Runs
  on any host; this is what `scripts/estimate_demo.py` measures.

Each source separates **acquisition** (live reads) from **normalization** (raw ->
canonical rows), and `bundle()` assembles a finalize-style bundle whose
`canonical_samples` validate against `canonical_sample.schema.json` and feed the
analysis worker. CodeCarbon fits the same `Source` shape and is a future adapter.

```sh
pip install -e "apps/collector[estimators]" -e apps/analysis   # psutil for live estimation
PYTHONPATH=apps/collector/src:apps/analysis/src python apps/collector/scripts/estimate_demo.py
# -> outcome=partial class=software_estimated gross_energy_j=3.17...
```

On a Linux/Intel host with a readable RAPL counter, `scripts/rapl_demo.py` measures
real package energy idle and under a generated CPU load (same `RaplSource` →
`bundle` → `analyze` path as the control plane's "Run now"):

```sh
PYTHONPATH=apps/collector/src:apps/analysis/src python apps/collector/scripts/rapl_demo.py [--zone ...] [--seconds 5] [--workers 4] [--json]
# idle    valid  software_estimated  15.036 J  3.01 W  coverage 1.00
# load x4 valid  software_estimated 158.015 J 31.60 W  coverage 1.00
```

It exits 2 with a permission hint when `energy_uj` is not readable.

## Meter adapters (#33)

`verdeflow_collector.adapters` holds the meter adapter contract
([`doc/protocol/METER_ADAPTER_CONTRACT.md`](../../doc/protocol/METER_ADAPTER_CONTRACT.md)):

- **`contract.py`:** the `MeterAdapter` lifecycle, failure signals, and the
  acquisition verdict.
- **`ina260.py`:** a TI INA260 adapter written against an injected transport.
- **`recorded.py`:** replays native recordings, faults included.
- **`conformance.py`:** `check_bundle`, re-normalization, and `run_fixture`.

Recorded INA260 fixtures live in `conformance/ina260/` (regenerate them with
`python3 conformance/ina260/make_fixtures.py`); they cover a clean capture, a
transient or persistent timeout, a disconnect, a gap, an overflow, a slow read,
reverse current, a wrong device, and wrong units.

The live INA260 transport (`adapters/smbus_transport.py`) needs the `[ina260]`
extra (`pip install -e 'apps/collector[ina260]'`, `smbus2`, MIT). The measure
command accepts `source: "ina260"`, with the device connection taken from the
commissioned instrument. Qualify a new INA260 on its Pi with
`scripts/ina260_bench.py` (`probe`, `measure` against a reference,
`disconnect-drill`) following
[`doc/protocol/INA260_QUALIFICATION.md`](../../doc/protocol/INA260_QUALIFICATION.md).

## Development

```sh
python3 -m venv .venv && . .venv/bin/activate
pip install -e ".[test]"
pytest
```

Tests validate the canonical output against the schema for the clean run and
every fault, and assert honest outcomes with raw/failure retention. The
collector's canonical output feeds the [energy analysis worker](../analysis/README.md);
a clean 10 W × 10 s run analyzes to 100 J (`simulated`), and a disconnect
analyzes to a `partial`, never a clean measurement.
