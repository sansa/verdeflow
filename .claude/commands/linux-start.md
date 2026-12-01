---
description: Bring up the VerdeFlow dev stack on this Linux machine and verify a real RAPL run
---

You are continuing VerdeFlow development on a fresh Linux machine. The repo is
cloned at the project root and `main` is up to date.

Follow `doc/contributing/LINUX_QUICKSTART.md` exactly:

1. Get oriented — read `AGENTS.md`, `CLAUDE.md`, `doc/PROJECT_STATUS.md`, and
   `doc/RUNNING_EXPERIMENTS.md` before acting.
2. Bring up the stack: dev PostgreSQL (`compose.dev.yml`), `bin/setup`,
   `bin/rails db:seed` (seeds `dev@verdeflow.local / verdeflow_dev_password`, a lab
   operator), the Python estimator deps, `VERDEFLOW_PYTHON`, then the server, the
   `bin/jobs` worker, and the UI. The worker runs cleanly on Linux.
3. Verify end-to-end in the browser: log in, commission a **RAPL** channel on the
   Devices page, author an experiment with the estimator picker, click **Run now**,
   and confirm a real `software_estimated` result. For RAPL, grant read on
   `/sys/class/powercap/intel-rapl:*/energy_uj` if the counter can't be read.

This is the first VerdeFlow measurement on real hardware here, so RAPL should
produce a genuine on-chip energy figure. Report whether the one-click RAPL run
succeeds and paste the result (outcome, class, gross energy J, coverage).

Then stop and ask whether to start issue **#85** (agent-side real measurement) or
the epic **#86** beginning with **#33** (physical meter adapter contract). Use the
issue-linked branch convention in `doc/contributing/GITHUB_WORKFLOW.md` and update
`doc/PROJECT_STATUS.md` in every implementation commit.
