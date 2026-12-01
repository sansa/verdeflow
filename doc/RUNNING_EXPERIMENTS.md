# Running a software-estimator experiment on your own hardware

This is the clone-and-run path for measuring energy with a **software estimator**
(no commissioned power meter): CPU-utilization × TDP (any host), the Intel **RAPL**
counter (Linux on Intel), or a synthetic **simulated** source. It uses the
one-click "Run now" execution model — the Rails control plane runs the Python
measurement on its own host and ingests the result.

> Honesty note: software-estimated and simulated results are clearly marked in the
> UI as "not a commissioned physical measurement". They are real only to the extent
> the estimator's model is (RAPL is a hardware energy counter; utilization × TDP is
> a model).

## What runs where

- **Real RAPL numbers** come from the host the **control plane** runs on, because
  "Run now" executes the measurement locally and reads `/sys/class/powercap/...`.
  So to measure your Linux machine's CPU energy with RAPL, run the stack **on that
  Linux machine**.
- The **Rust agent** (`apps/agent`) exercises the distributed attempt lifecycle —
  grant/lease/fencing and an honest run report — against a running control plane.
  With `--measure` (#85) a **collector** agent measures for real on its own host:
  it fetches its spec, runs the measure pipeline locally (RAPL / utilization /
  CodeCarbon), and uploads the samples, which the control plane seals and
  re-analyzes. So a Pi or second Linux box can measure itself while the stack runs
  elsewhere. See [the agent README](../apps/agent/README.md#real-measurement-collector-85).

## Prerequisites (per host)

- Ruby 3.3.5 (rbenv), Node 20+, Python 3.9+, Docker (for the dev PostgreSQL), and
  the PostgreSQL 16 client tools.
- Python packages: `psutil` for the utilization estimator; `codecarbon` for the
  CodeCarbon estimator (`pip install 'apps/collector[estimators]'` and/or
  `[codecarbon]`). RAPL and simulated need no Python dependencies.

## Linux machine — RAPL or utilization, one click

From the repo root:

```bash
# 1. Dev PostgreSQL (binds 127.0.0.1:55432 by default)
docker compose -f compose.dev.yml up -d --wait postgres

# 2. Control plane
cd apps/control_plane
export PGHOST=127.0.0.1 PGPORT=55432 PGUSER=verdeflow PGPASSWORD=verdeflow_dev
bin/setup                 # bundle, generate local credentials (gitignored), prepare the four databases
# Python the measurement subprocess will use. Point it at an interpreter that has
# psutil (a venv is fine); RAPL/simulated work with any python3.
python3 -m pip install --user psutil
export VERDEFLOW_PYTHON=python3

# 3. Processes (three terminals, same env)
bin/rails server              # http://localhost:3000
bin/jobs                      # Solid Queue worker (runs the measurement job)
#   On Linux the worker runs the measurement cleanly. (On macOS the worker can
#   segfault inside the pg native extension when a job forks a subprocess; that is
#   a macOS-only issue and does not occur here.)

# 4. UI (separate terminal, from apps/ui)
cd ../ui && npm install && npm run dev   # http://localhost:5173, proxies to :3000
```

Create a login once (idempotent dev seed — a researcher who is also a lab
operator, so it can commission devices, plus a "Dev lab" project):

```bash
cd apps/control_plane
bin/rails db:seed
# prints: dev@verdeflow.local / verdeflow_dev_password
# override with VERDEFLOW_SEED_EMAIL / VERDEFLOW_SEED_PASSWORD
```

Then in the browser (http://localhost:5173):

1. Open your project → **Create plan**.
2. In **Measurement method**, choose the estimator (Intel RAPL, CPU utilization ×
   TDP, or CodeCarbon), set the window, click **Generate manifest**, then **Submit
   draft manifest**.
3. **Accept** the manifest → **Start run** → on the run page click **Run now**.
4. The result card shows the outcome (`valid`/`partial`/`failed`),
   `measurement_class`, gross energy (J), coverage, and a sealed `canonical_samples`
   artifact.

### Where raw evidence is stored

Each run's sealed samples (`canonical_samples`, and `native_samples` with the raw
counter readings) are written read-only under `apps/control_plane/storage/artifacts/`
(override with `VERDEFLOW_ARTIFACT_ROOT`) and must match their sealed digest. Back
that directory up with the database. The manifest page's **Export raw data** button
downloads a ZIP: manifest.json, runs.csv, and each run's results and samples.

### RAPL permission

`/sys/class/powercap/intel-rapl:*/energy_uj` is often root-readable only (a
side-channel mitigation). If a RAPL run fails to read the counter, grant read
access to the user running `bin/jobs`, e.g.:

```bash
sudo chmod -R a+r /sys/class/powercap/intel-rapl:0    # simplest, non-persistent
```

Adjust the zone in the manifest (`config.zone_path`) if your package is not
`intel-rapl:0`. The utilization estimator needs no special permission.

To check the counter without the stack, run
`PYTHONPATH=apps/collector/src:apps/analysis/src python3 apps/collector/scripts/rapl_demo.py`:
it measures idle and under a generated load, and power should rise clearly under load.

## Raspberry Pi

The Pi has no Intel RAPL. Two useful things to run:

1. **Real utilization-estimated energy, one click** — run the same stack on the Pi
   (ARM build of PostgreSQL via Docker, Ruby, Node, `psutil`) and use the **CPU
   utilization × TDP** estimator with a TDP figure for the Pi's SoC. Identical flow
   to the Linux section.
2. **Distributed attempt path** — point the Rust agent on the Pi at the control
   plane running on your Linux machine to validate grant/lease/fencing and the
   honest run report:

   ```bash
   cd apps/agent && cargo build        # std-only, no network needed to build
   # Start a run in the UI with an instrument that issues an agent grant, then:
   ./target/debug/vf-agent --attempt <id> --grant <vfgrant_secret> \
       --host <linux-machine-ip> --port 3000 --machine <this-pi-identity>
   ```

   This reports `start` → runs the bounded (simulated) workload → `complete`, each
   authorized by the grant; a fenced/expired/cancelled attempt yields no success.
   Wiring the Pi's on-board power counter into a collector source is the next step.

## Troubleshooting

- **Worker segfault on macOS** — expected; use Linux for the worker, or run a single
  job synchronously for a demo: `bin/rails runner 'RunExecutionJob.perform_now("<run-public-id>")'`.
- **`Could not start the measurement`** in the UI — check the `bin/jobs` log; a RAPL
  permission error or a missing `psutil` for the utilization estimator are the usual
  causes.
- **Nothing happens after Run now** — ensure `bin/jobs` is running; the button only
  enqueues the job.
