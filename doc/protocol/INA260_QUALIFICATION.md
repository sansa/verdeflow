# INA260 qualification procedure (issue #34)

How to qualify a TI INA260 on a Raspberry Pi as a VerdeFlow instrument before any measurement taken with it is trusted. It implements the hardware checks of [#34](https://github.com/sansa/verdeflow/issues/34) against the [meter adapter contract](METER_ADAPTER_CONTRACT.md):
- the adapter preserves native data and emits normalized samples with provenance and quality flags;
- timestamps, units, and coverage are checked against a reference;
- disconnect and reattach produce explicit records;
- access is limited to the commissioned channel.

Every step writes a **qualification record** (`verdeflow.ina260.qualification`, JSON). The record contains the native recording, so each figure can be re-derived. Keep the records with the commissioning evidence, and attach them to the instrument's registry entry.

## 0. Prerequisites

**Hardware**
- A Raspberry Pi (the acquisition host).
- An INA260 breakout.
- The device under test and its DC supply.
- A **reference instrument**: a bench DMM able to measure the rail voltage, and the current in series (or a known resistive load). Its accuracy bounds what you can claim.
- Short, adequately rated wiring.

**Wiring**
1. Place the INA260 **in series, high-side,** in the DC supply path of the device under test. The INA260's VIN+ goes towards the supply and VIN− towards the load.
2. Connect it to the Pi's I2C: SDA on GPIO2, SCL on GPIO3, VCC on 3.3 V, and GND.
3. Set the address with A0/A1 (default 0x40).
4. Keep the supply within the INA260's and the breakout's ratings: bus ≤ 36 V and the board's current rating.
5. For a Raspberry Pi 5 as the device under test, check that the insertion point keeps USB-C Power Delivery working. A Pi 5 that cannot negotiate its supply falls back to a lower-current mode; check `vcgencmd get_throttled` and the boot messages.
6. Photograph the wiring for the record.

**Software on the Pi**
```bash
sudo raspi-config nonint do_i2c 0        # enable I2C (or dtparam=i2c_arm=on in config.txt)
sudo usermod -aG i2c "$USER"             # then log out and in; never run the collector as root
ls /dev/i2c-1                            # the GPIO-header bus
git clone <repo> && cd verdeflow
python3 -m venv ~/.venvs/verdeflow && . ~/.venvs/verdeflow/bin/activate
pip install -e 'apps/collector[ina260]' -e apps/analysis
export PYTHONPATH=apps/collector/src:apps/analysis/src
alias bench='python3 apps/collector/scripts/ina260_bench.py --bus 1 --address 0x40 --operator "<name>"'
```

## 1. Identity and access

```bash
bench probe
```
Expect `manufacturer 0x5449, die 0x2270, config 0x6127 -> INA260`.
- **Wrong IDs:** a different device is answering at that address. Stop.
- **Permission error:** the user is not in the `i2c` group.
- **Missing bus:** I2C is not enabled.

The tool opens only `/dev/i2c-<bus>` and talks only to the given address.

## 2. Static reference check (units and accuracy)

At two or more steady operating points, for example the device idle and under a steady load:
1. Read the reference DMM: rail voltage at the INA260's VIN−, and current in series.
2. Run, at the same time:
   ```bash
   bench measure --seconds 30 --rate 100 --ref-voltage <V> --ref-current <A> \
     --ref-instrument "<DMM model, serial>" --tolerance-pct 2 --step reference_idle --out q2_idle.json
   ```
3. The tool prints mean and stdev of voltage, current, and v·i power, the relative error against the reference, and PASS/FAIL. It also requires a clean acquisition (no gaps or flags).

The ±2 % tolerance is the default acceptance; tighten it if your reference allows. It must stay wider than the reference instrument's own uncertainty. Record the measured errors: they become the instrument's declared `accuracy_class` in the registry (step 6). Until then, the calibration status stays `uncalibrated` and no accuracy is claimed.

## 3. Timing and coverage

```bash
bench measure --seconds 60 --rate 100 --step timing_100hz --out q3_100.json
bench measure --seconds 60 --rate 400 --averaging 1 --conversion-us 588 --step timing_400hz --out q3_400.json
```
Check `achieved_rate_hz`, the interval median and p95, the read latency p95 and max, and the coverage. The highest rate with full coverage and no `read_latency` or `missing_samples` flags is this host's **supported rate**; manifests should stay below it. The adapter refuses rates faster than the device produces results (averaging × conversion times).

## 4. Disconnect and reattach

```bash
bench disconnect-drill --seconds 30 --out q4_drill.json
```
Unplug the INA260 (or its SDA/SCL) partway through when prompted, then reattach it when prompted.
- **Expect:** the first acquisition `failed` with failure `disconnect` (or `timeout`), samples only up to the unplug point, and the native recording ending in an error row. Then a clean acquisition after reattach.
- **Interrupted supply:** unplugging the INA260 interrupts the device-under-test's supply, so do this with a device that may lose power.

## 5. End-to-end through VerdeFlow

1. **Commission** on the Devices page (lab operator):
   - **Host:** the Pi, role `collector`.
   - **Instrument:** model `INA260`, driver `ina260`, with its I2C bus and address.
   - **Channel:** capability `hardware_measured`, `raw_current_voltage`, `dc_rail`, host clock, with channels `ch_i` (current, A) and `ch_v` (voltage, V). Move the channel to **available**.
2. **Author a manifest** with an `ina260` instrument bound to that channel (`resource_id`) and `resources.collector_host` set to the Pi.
3. **Run it** with the agent on the Pi:
   ```bash
   vf-agent --measure --attempt <id> --grant <vfgrant_…> --machine reg:host/<pi> \
     --python ~/.venvs/verdeflow/bin/python --repo-root ~/verdeflow --host <control-plane> --port 3000
   ```
4. **Check the run:**
   - a `hardware_measured` result whose energy matches v·i × time from step 2;
   - sealed `native_samples` (the INA260 recording) and `canonical_samples`;
   - the result's `acquisition` verdict.

## 6. Record the commissioning

Attach records `q2`–`q4` (or their digests) to the instrument. Set its calibration:

```json
{"status": "calibrated", "reference": "<DMM model/serial, procedure INA260_QUALIFICATION v1>",
 "performed_at": "<date>", "accuracy_class": "<worst |error| from step 2>%", "notes": "<supported rate>"}
```

Until this is done, results from the channel carry `accuracy_class: null` and must not be presented as having a known accuracy.
