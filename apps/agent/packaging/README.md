# Installing the device agent on a Raspberry Pi (or any Linux lab machine)

The device agent (`vf-agent --daemon`) runs all the time under systemd. It:

- connects to the control plane with the host's **device token**, which is valid until you revoke it;
- sends a **heartbeat** every 10 s, so the Devices page shows the machine as online;
- reports the machine's **inventory** (OS, kernel, board, CPU, memory, firmware, runtimes) and the
  **measurement sources** it finds (Raspberry Pi 5 PMIC, PowerJoular, CodeCarbon, Intel RAPL, CPU
  utilization). It does this when it starts, about hourly, and when you press **Refresh**, but never
  while it runs a measurement;
- starts the roles a run assigns to this machine (target, collector, load generator) by itself, so
  nothing has to be pasted on the device.

## 1. On the control plane

1. **Expose the API.** The API must be reachable from the device: run Rails with `bin/rails server -b 0.0.0.0 -p 3000`
   and allow port 3000 through the firewall for the device only. Use a wired network or a router for
   experiments. Over a phone hotspot the round trip is 150–400 ms, which loosens the clock alignment
   between machines.
2. **Add the machine.** On the Devices page, click **Add machine** and enter a name such as `pi-01` and a role.
   This creates the machine and its agent token together. Copy the token: it is shown only once. You can
   create more tokens later on the machine's page.
4. **Copy the agent to the device** from the repository root:

   ```sh
   apps/agent/scripts/sync_to_device.sh <user>@<device>
   ```

   This copies the agent's source, the collector, and the analysis package to `~/verdeflow` on the device.

## 2. On the device

```sh
# Rust (Raspberry Pi OS Bookworm ships 1.63; the agent needs 1.74+)
curl https://sh.rustup.rs -sSf | sh && source ~/.cargo/env

cd ~/verdeflow/apps/agent && cargo build --release
sudo packaging/install-device-agent.sh --control-plane <control-plane-ip>:3000
```

The installer asks for the token, so it never appears on the command line or in your shell history.
It then:

- copies the agent to `/usr/local/bin/vf-agent`;
- writes `/etc/verdeflow/vf-agent.env` (mode 600) with the control plane address, the token, and the Python and checkout paths;
- installs and starts `vf-agent.service`, running as your user;
- adds your user to the `video` group, which `vcgencmd` (the PMIC) needs.

Follow the agent's log with:

```sh
journalctl -u vf-agent -f
# [vf-agent] vf-agent 0.1.0 daemon reporting to 10.178.178.62:3000
```

Within about 10 s the machine shows **Online** in the Devices list. Its page then shows the machine's
details and the measurement sources it found.

## 3. Choose what to measure with

Every detected source becomes an instrument automatically, for example the Raspberry Pi 5 PMIC or
PowerJoular. A source that stops being detected goes to maintenance until it is detected again. To add a
meter the agent cannot detect, such as an Otii Arc or an INA260, use **Add an instrument by hand** on the
machine's page.

When you create an HTTP load test, the form's **Measure with** list offers the machine's available
instruments, marked with the agent's online or offline status. Runs that use one are given to this
machine's agent automatically.

| Source | Trust | Boundary |
| --- | --- | --- |
| Raspberry Pi 5 PMIC (`vcgencmd pmic_read_adc`) | hardware measured, uncalibrated | sum of V × A over the board's regulated DC rails. It excludes the 5 V input conversion and USB devices, and reading it costs a little CPU on the board |
| PowerJoular | software estimate | on a Pi, a CPU power model driven by utilization. It cannot see memory, storage, or network work |
| CodeCarbon | software estimate | host energy model |
| Intel RAPL | software estimate | CPU package counter (x86 only) |
| CPU utilization × TDP | software estimate | process utilization × a declared TDP |

### PowerJoular on Raspberry Pi OS Bookworm

A PowerJoular binary built for a newer system cannot start on Bookworm (glibc 2.36). It fails with
`version 'GLIBC_2.38' not found`. The agent detects this: the source shows as *installed but cannot
run* with that message, and its instrument goes to maintenance. Build PowerJoular on the Pi instead (it is
written in Ada):

```sh
sudo apt install gnat gprbuild git
git clone https://github.com/joular/powerjoular && cd powerjoular
gprbuild                      # builds obj/powerjoular
sudo install -m 0755 obj/powerjoular /usr/bin/powerjoular
timeout 4 powerjoular -f /tmp/pj.csv; cat /tmp/pj.csv   # rows of power readings
```

Then click **Refresh details** on the machine's page. The instrument becomes available again.

## Deploying the software under test

A load test can deploy its service from one of the project's images (project → **Images**). When a series
starts, it hands a deployment to the target machine's agent. The agent then:

1. logs in to the registry with a throwaway Docker config (the token is passed on stdin and deleted after the pull);
2. pulls the images by digest;
3. starts them with `docker compose` (project `verdeflow`, which replaces the previous stack);
4. waits for the readiness probe.

The runs start only once the service is ready. A database can get an added round-trip latency, applied with
`tc netem` from a helper container that shares the database's network.

The agent's user must be able to run Docker. The installer adds it to the `docker` group; log out and back in
(or restart the service) for that to take effect. Check with `sudo -u <user> docker ps`.

## Checks on every Pi run

- **Quiet start.** Before the collector starts, it waits until the board's power has settled: two
  consecutive 2 s means within 3%, for at most 45 s. You can set this in the PMIC instrument's config
  (`"quiet": {"max_wait_s": 60, "settle_pct": 3, "max_w": 3.2}`), or turn it off with `"quiet": false`. A run
  that starts on an unsettled board is **partial** (flag `not_quiet`).
- **Throttling.** `vcgencmd get_throttled` is read just before and just after the measurement.
  Under-voltage, frequency capping, throttling, or the soft temperature limit at either end, or one that
  occurred during the run, makes the run **partial** (flag `throttled`).

  Partial runs are shown, with the reason on the run page, but are not averaged into energy statistics.
  The readings are kept in the run's native evidence.
- **Host activity.** Alongside the power samples, the collector records what the CPUs did during the
  measured window (`raw.host_activity` in the run's native evidence, `native_samples.json` in the raw-data
  export). It never makes a run partial. It records:
  - **per container** of the deployed stack: CPU time (user and system) and context switches;
  - **for the whole board:** CPU time by mode, context switches and interrupts;
  - **CPU idle states:** time in each idle state, and its share of the window.

  This separates work (CPU time per request) from waiting, e.g. when added database latency changes energy
  per request.
- **Device details.** The machine's page also reports its storage (NVMe, SD card, or USB/SATA, with model
  and size) and the CPU frequency cap in force. Press **Refresh details** after changing either.

## Updating, stopping, revoking

- **Update.** From the repository root on the control-plane machine, run:

  ```sh
  apps/agent/scripts/update_device.sh <user>@<device>
  ```

  It syncs the sources, builds on the device, and, if the binary changed, installs it and restarts the service.
  It then checks that the service is back up. `sudo` on the device asks for its password once.
  - **Busy agent:** if a run is in progress (the agent has a collector, load generator or deployment running),
    the script builds but does not restart, and exits with status 3. Rerun it when the run is over, or pass
    `--force`.
  - **Which version:** the synced commit is written to `~/verdeflow/.synced-commit` on the device.
  - **By hand on the device:** `~/verdeflow/apps/agent/packaging/update-installed-agent.sh` does the same build,
    install and restart.

- **Stop.** Use `sudo systemctl stop vf-agent`. The card then shows **Offline** within about 35 s. To keep it from
  starting at boot, also run `sudo systemctl disable vf-agent`.
- **Decommission.** On the machine's page, click **Decommission**. This revokes its tokens and retires the
  machine and its instruments, while keeping its run history. It is refused while a run is using the machine.
- **Revoke.** On the machine's page, click **Revoke** on the token. The agent is refused at its next heartbeat and
  logs that the token was refused. Create a new token and run the installer again to reconnect.
- **Inspect.** `vf-agent --inventory` prints the inventory the agent would send, as JSON.
