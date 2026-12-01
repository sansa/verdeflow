# Linux quickstart — continue VerdeFlow here

A short runbook for picking up development (or a coding agent) on a fresh Linux
clone. The deeper, hardware-oriented guide is
[doc/RUNNING_EXPERIMENTS.md](../RUNNING_EXPERIMENTS.md); this is the fast path to a
working stack plus what to work on next.

## Get oriented first

Read, in order: [AGENTS.md](../../AGENTS.md), [CLAUDE.md](../../CLAUDE.md),
[doc/PROJECT_STATUS.md](../PROJECT_STATUS.md), and
[doc/RUNNING_EXPERIMENTS.md](../RUNNING_EXPERIMENTS.md). What's already merged and
working on `main`: software estimators end-to-end (RAPL / utilization / CodeCarbon)
via one-click run execution, device commissioning, and agent connectivity (last
seen + run agent timeline).

## Bring up the stack

```bash
# 1. Dev PostgreSQL 16 (binds 127.0.0.1:55432)
docker compose -f compose.dev.yml up -d --wait postgres

# 2. Control plane (from apps/control_plane)
cd apps/control_plane
export PGHOST=127.0.0.1 PGPORT=55432 PGUSER=verdeflow PGPASSWORD=verdeflow_dev
bin/setup                 # bundle, generate local credentials (gitignored), prepare the four databases
bin/rails db:seed         # -> dev@verdeflow.local / verdeflow_dev_password (lab operator)

# 3. Python estimators (RAPL/simulated need none; utilization needs psutil; CodeCarbon its own extra)
python3 -m pip install -e 'apps/collector[estimators]'      # add [codecarbon] if wanted
export VERDEFLOW_PYTHON=python3

# 4. Three processes (same env): server, worker, UI
bin/rails server              # http://localhost:3000
bin/jobs                      # Solid Queue worker — runs clean on Linux
cd ../ui && npm install && npm run dev   # http://localhost:5173, proxies to :3000
```

The macOS `pg`/fork worker segfault does **not** apply on Linux, so `bin/jobs`
executes the measurement job normally here.

## Verify the full flow (first real hardware run)

Log in at http://localhost:5173 with the seeded account, then:

1. **Devices** → commission a RAPL instrument/channel (or an INA260 for later DC
   work) and move the channel to **available**.
2. A project → **Create plan** → **Measurement method** picker → choose **Intel
   RAPL** → **Generate manifest** → **Submit** → **Accept** → **Start run** → **Run
   now**.
3. Confirm a real `software_estimated` result (outcome, class, gross energy J,
   coverage) and the sealed `canonical_samples` evidence.

This is the first time VerdeFlow reads a genuine on-chip energy counter rather than
a model. If a RAPL run can't read the counter, grant read on
`/sys/class/powercap/intel-rapl:*/energy_uj` (see the RAPL note in
RUNNING_EXPERIMENTS.md).

## What to work on next

- **[#85](https://github.com/sansa/verdeflow/issues/85)** — agent-side real
  measurement: have this host's agent/collector run the measure pipeline and stream
  real samples (distributed counterpart of the one-click path).
- **[#86](https://github.com/sansa/verdeflow/issues/86)** (epic) — external power
  meter end-to-end, starting with
  **[#33](https://github.com/sansa/verdeflow/issues/33)** (physical meter adapter
  contract + conformance fixtures, testable without hardware).

Follow the issue-linked branch convention in
[GITHUB_WORKFLOW.md](GITHUB_WORKFLOW.md) and update `doc/PROJECT_STATUS.md` in every
implementation commit.
