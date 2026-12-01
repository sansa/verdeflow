# Meter adapter contract v1.0.0

**Status:** proposed contract (issue [#33](https://github.com/sansa/verdeflow/issues/33)). It defines what every meter adapter, physical or software, implements between an instrument's native output and the canonical sample stream of the [measurement protocol](MEASUREMENT_PROTOCOL.md). The first physical target is a **TI INA260 on a Raspberry Pi** (epic [#86](https://github.com/sansa/verdeflow/issues/86)). The live INA260 I2C transport and its on-hardware qualification are [#34](https://github.com/sansa/verdeflow/issues/34).

Code: [`apps/collector/src/verdeflow_collector/adapters/`](../../apps/collector/src/verdeflow_collector/adapters/), comprising `contract.py`, `ina260.py`, `recorded.py`, and `conformance.py`. Schemas: [`instrument.ina260-1.0.0`](../../schemas/v0.1/plugins/instrument.ina260-1.0.0.schema.json) (manifest settings) and [`native/ina260_recording-1.0.0`](../../schemas/v0.1/native/ina260_recording-1.0.0.schema.json) (raw evidence). Fixtures: [`apps/collector/conformance/ina260/`](../../apps/collector/conformance/ina260/).

The contract is hardware-free. An adapter reaches its device only through an injected **transport**, so the lifecycle, normalization, failure handling, and conformance fixtures all run in CI without the instrument.

## 1. Lifecycle

`discover → validate → prepare → start → collect → stop → finalize`, plus `health()` (lab spec LAB-COL-02). An operation out of order raises `LifecycleError`.

| Operation | Contract |
| --- | --- |
| `discover()` | Returns the capability descriptor (`capability_descriptor.schema.json`). It does not change device state. |
| `identity()` | Returns the adapter and device identity (§3). |
| `validate(config)` | Raises `ConfigInvalid` for any setting the device or the commissioned path does not allow. |
| `prepare(config)` | Validates the config, then verifies the device is the commissioned one (`DeviceMismatch` otherwise), then configures it. |
| `start()` / `stop()` | Begin and end acquisition. `start` fixes the stream origin `t0` (UTC). |
| `collect()` | Acquires until the window ends or acquisition fails. A device fault **never escapes as an exception**: it is recorded, and it ends or degrades acquisition (§7). |
| `finalize()` | **Always** returns a bundle (§2), after a failure too, so native evidence and the failure reason are never lost (LAB-COL-05). |
| `refused_bundle(error)` | A complete `failed` bundle for an acquisition refused before it started (invalid config, wrong device). |

`run_acquisition(adapter, config)` drives the whole lifecycle and turns a refusal at `prepare` into a `failed` bundle instead of an exception.

## 2. The bundle

| Key | Content |
| --- | --- |
| `identity` | §3. |
| `capability` | The capability descriptor: `measurement_class`, `observable`, `boundary`, `clock`, `channels`, `native_rate_hz`, and `accuracy_class` (null until calibrated). |
| `calibration` | §6. |
| `native` | The native evidence (§5), sealed as the run's `native_samples` artifact. |
| `canonical_samples` | The canonical stream (`canonical_sample.schema.json`), or `null` when acquisition never started. |
| `canonical_digest` | A digest of `canonical_samples`, or `null` when there are none. |
| `acquisition` | The verdict: `{outcome: success \| partial \| failed, expected_samples, collected_samples, coverage_fraction, failure, flags}`. |

## 3. Identity

`adapter`, `adapter_version`, `model`, `device_id` (a stable device address, e.g. `i2c-1:0x40`), `instrument_ref` and `channel_ref` (the commissioned registry entries), `driver` (the transport library and its version), `firmware` (or the die revision, where the device reports one), and `contract_version`. Agent, target, and instrument identities are never conflated (LAB-COL-04): this is the instrument and adapter only. The provenance in the canonical stream's `source` carries `instrument_id`, `channel_ref`, `adapter`, and `adapter_version`.

## 4. Units, timestamps, and clock basis

- **Allowed units per quantity:** current `A`/`mA`, voltage `V`/`mV`, power `W`/`mW`, energy `J`/`Wh`. Any other unit raises `InvalidUnits`.
- **Canonical streams for analysis use base units** (A, V, W, J). Native scale factors (LSBs) and native units are recorded in the native evidence, so every conversion is auditable (protocol §3).
- **Sample time** `t` is seconds since `t0` on the declared clock. Intervals come from the actual timestamps; uniform spacing is never assumed.
- **Clock basis:** a device that timestamps its own samples declares `device_monotonic`. A device without a clock, such as the INA260, is timestamped by the acquisition host's monotonic clock, anchored at a host-UTC `t0`. Its stream declares `host_utc`, or `ntp_disciplined` when commissioning confirms the host clock is disciplined. The native record names the basis (`host_monotonic`).
- **Multi-quantity readings:** current and voltage read together carry the **same** `t`, because the analysis pairs them by timestamp. The time the reads take (`latency_s`) is recorded per reading, and a slow read flags its sample (§7).

## 5. Native evidence

The native record is the **raw evidence of record**: register values exactly as read, the host timestamps, device identity, the LSBs and units, the settings, the calibration, every read error as a row of its own, and the failure. It is retained and sealed even when acquisition failed. Normalization from native to canonical is deterministic, so a sealed native file always re-normalizes to the same canonical stream. The conformance suite checks this (`check_renormalization`).

A failed read is an **error row** (`{t, error: "timeout" | "disconnect"}`): a gap in the data, never a fabricated value. The INA260 record format is [`native/ina260_recording-1.0.0`](../../schemas/v0.1/native/ina260_recording-1.0.0.schema.json).

## 6. Calibration metadata

`{status, reference, performed_at, accuracy_class, notes}`, where `status` is one of `uncalibrated`, `factory`, `calibrated`, or `not_applicable` (simulated and software sources).

- **No physical-accuracy claim before calibration:** `accuracy_class` stays `null` and the uncertainty is *unknown*, never zero (protocol §9). The conformance suite rejects an accuracy class on an uncalibrated hardware channel.
- **Commissioning:** calibration is a property of the commissioned instrument in the registry, recorded there by #34. It is never set by a manifest.

## 7. Failure signals and outcomes

| Signal | Raised / recorded as | Acquisition | Result (analysis ≥ 0.2.0) |
| --- | --- | --- | --- |
| Unsupported setting | `ConfigInvalid` at validate/prepare | `failed`, no samples | `failed`, no energy |
| Wrong device at the commissioned address | `DeviceMismatch` at prepare | `failed`, no samples | `failed`, no energy |
| Native data in the wrong units or LSBs | `InvalidUnits` at normalize | rejected | — |
| A single read timeout | `transient_timeout` flag, error row | `partial` | `partial`: the gap lowers coverage |
| `max_consecutive_timeouts` timeouts in a row | `failure.kind = timeout` | `failed` | `failed`, no energy |
| Device stops responding (I2C remote I/O error) | `failure.kind = disconnect` | `failed`, native data kept | `failed`, no energy |
| A gap (reading > 1.5 periods after the previous one) | `missing_samples` flag | `partial` | `partial`: the gap is neither integrated nor counted |
| Device overflow flag | sample `quality = clipped`, `clipped` flag | `partial` | `partial`, `clipped` |
| Read slower than half a period | sample `quality = suspect`, `read_latency` flag | `partial` | `partial`, `suspect_span` |
| Timestamps going backwards | sample `suspect`, `clock_anomaly` flag | `partial` | `partial` or `failed`, `clock_unaligned` |
| Undecodable reading | `malformed_sample` flag, kept in native only | `partial` | `partial`, `suspect_span` |

**The result is never better than the acquisition.** `analyze(..., acquisition=)` (analysis 0.2.0) caps the outcome:
- a `failed` acquisition is a `failed` measurement with no energy;
- a `partial` acquisition is at least `partial`;
- the verdict is recorded on the result (`result.acquisition`).

Independently of the verdict, analysis 0.2.0 excludes **gaps** (any interval longer than 1.5 × the median interval) from both integration and coverage for power and current/voltage streams, so no energy is interpolated across missing data. Energy counters are exempt: a counter accumulates while unread. Both server paths pass the collector's verdict to the analysis: the one-click `RunExecutionJob`, through the measure command, and the agent upload.

## 8. Conformance

`conformance.check_bundle(bundle)` returns contract violations; an empty list means the bundle conforms.
- **Bundle checks:**
  - every bundle key and every required identity and capability field is present;
  - calibration status is known, and there is no accuracy class without calibration;
  - native evidence is retained;
  - the acquisition verdict is honest: a failure is `failed`, a flagged or short acquisition is never `success`, and coverage is at most 1;
  - stream class, observable, and boundary match the capability;
  - provenance carries the adapter and its version;
  - units are allowed and match each channel;
  - no sample is null, and no sample is timestamped after the failure point (no fabricated data);
  - time only moves backwards with a `clock_anomaly` flag;
  - the digest matches.
- **`run_fixture`** drives an adapter through a recorded fixture and compares the outcome, flags, failure kind, and sample count with the fixture's `expect` block. The test suite also validates each canonical stream, capability, and native record against its JSON Schema, and checks that analysis gives the expected energy.
- **Fixtures** ([`conformance/ina260/`](../../apps/collector/conformance/ina260/), regenerated by `make_fixtures.py`): a 5.1 V, 0.8 A rail sampled at 5 Hz for 2 s.

| Fixture | Exercises | Expected acquisition / result |
| --- | --- | --- |
| `valid_steady` | clean capture | success / valid, 8.16 J |
| `reverse_current` | two's-complement current | success / valid, −8.16 J (not clipped) |
| `transient_timeout` | one timeout | partial / partial (coverage 0.8) |
| `persistent_timeout` | three consecutive timeouts | failed (timeout) / failed, no energy |
| `disconnect` | device stops responding | failed (disconnect) / failed, no energy, native kept |
| `missing_samples` | 0.8 s gap | partial / partial (coverage 0.6, 4.90 J) |
| `overflow` | overflow flag | partial (clipped) / partial |
| `read_latency` | 150 ms read | partial / partial |
| `device_mismatch` | wrong manufacturer/die ID | failed (device_mismatch), no samples |
| `invalid_units` | wrong current LSB in a recording | rejected (`InvalidUnits`) |

The suite also runs the simulated collector through `check_bundle` with every fault. That proves the contract on two divergent shapes, hardware raw I·V and simulated power, as the [design's validation discipline](../design/MANIFEST_AND_INSTRUMENT_MODEL.md#validation-discipline-prove-the-model-against-two-shapes-before-freezing) requires.

**Adding an adapter:**
1. Implement `MeterAdapter` over a transport.
2. Write a native-recording schema and a plugin schema (acquisition settings only).
3. Write recorded fixtures for the same failure classes.
4. Pass `run_fixture` and `check_bundle`, with re-normalization.

## 9. INA260 on a Raspberry Pi: platform constraints

### Device

Register values below are from the TI INA260 datasheet. They are **to be confirmed against the actual part at commissioning (#34)**: the adapter refuses a device whose manufacturer or die ID differs.

| Property | Value |
| --- | --- |
| Interface | I2C, 7-bit address `0x40`–`0x4F` (A0/A1 pins) |
| Identity | manufacturer ID register `0xFE` = `0x5449`; die ID register `0xFF` = `0x2270` |
| Current | register `0x01`, two's complement, **1.25 mA/LSB**, integrated shunt (no calibration register) |
| Bus voltage | register `0x02`, **1.25 mV/LSB** (bit 15 always 0), 0–36 V |
| Power | register `0x03`, **10 mW/LSB**; recorded natively as a cross-check, not used for energy |
| Mask/Enable | register `0x06`: bit 2 math overflow (→ `clipped`), bit 3 conversion ready |
| Configuration | register `0x00`: averaging 1–1024, bus and shunt conversion times 140 µs–8.244 ms, mode; power-on default `0x6127` |
| Rating | 36 V bus and 15 A continuous (check the breakout board's own limits) |

Observable `raw_current_voltage`, boundary `dc_rail`, class `hardware_measured`. Energy is ∫v·i over the host timestamps, which is why voltage and current share each `t`.

### Settings (the `instrument.ina260` 1.0.0 manifest payload)

- **Allowed:** `sample_rate_hz` (≤ 1000 Hz), `averaging`, `bus_conversion_time_us`, `current_conversion_time_us`, `max_consecutive_timeouts`.
- **Device rate limit:** the adapter **refuses a sample rate faster than the device produces new results**, which is once per `averaging × (bus + current conversion time)`. Faster polling would only re-read stale values. For example, the defaults (1, 1100 µs, 1100 µs) allow up to about 454 Hz.
- **Not manifest settings:** the I2C bus and address, the wiring, and the calibration belong to the commissioned instrument in the registry. A manifest that sets them is rejected (`examples/manifest_invalid_ina260_device_setting.json`).

### Software (SDK) and licensing

- **Chosen: [`smbus2`](https://pypi.org/project/smbus2/)** (MIT), a pure-Python wrapper over the kernel's `i2c-dev` interface. It has no other dependencies, needs no root, and the adapter's register-level reads keep full control of read order, timing, and error mapping. MIT is compatible with this repository's Apache-2.0 licence.
- **Considered:**
  - Adafruit CircuitPython INA260 (MIT): it pulls in the Blinka compatibility layer and platform detection, and hides register-level errors and timing behind properties.
  - Shelling out to `i2c-tools`: too slow, and returns no structured errors.
- **Optional extra:** `smbus2` will be an optional `[ina260]` extra of the collector, added with the live transport in #34, like `[estimators]`. CI and the conformance suite do not need it.

### Operating system and access

- **OS:** Raspberry Pi OS (Debian-based, 64-bit).
- **Enabling I2C:** use `raspi-config` (Interface options → I2C) or `dtparam=i2c_arm=on` in `config.txt`. The bus appears as `/dev/i2c-1` on the GPIO header (SDA GPIO2, SCL GPIO3).
- **Bus speed:** the default is 100 kHz. `dtparam=i2c_arm_baudrate=400000` raises it if the wiring allows, which commissioning checks.
- **Permissions:** run the collector as an unprivileged user in the `i2c` group, never as root.
- **Access limited to the commissioned channel** (#34 acceptance criterion): the transport opens only the commissioned bus and address, and `validate()` refuses addresses outside the INA260 range.

### Timing on Linux

The INA260 has no clock, so timestamps come from the Pi's monotonic clock, taken around the register reads.
- **Read time:** each reading is four 16-bit register reads (current, bus voltage, power, mask/enable), a few hundred microseconds to about 2 ms depending on bus speed.
- **Scheduling:** Python and Linux scheduling add jitter. The adapter records `latency_s` per reading, marks a slow read `suspect`, and turns a late reading (> 1.5 periods) into a gap rather than back-filling.
- **Achievable rate:** the rate actually achievable on the target Pi, and its timing error against a reference, are measured in #34.

### Wiring and safety

- **Placement:** the INA260 goes **in series, high-side, in the DC supply path** of the device under test, so the whole supply current flows through its integrated shunt.
- **Power-path checks at commissioning (#34 / #14),** confirmed and documented there rather than assumed here:
  - A Raspberry Pi 5 negotiates its supply over USB-C Power Delivery. An insertion point that breaks the CC/PD lines may make the Pi fall back to a lower-current supply mode.
  - Keep the supply within the INA260 and breakout ratings.
  - Use short, adequately rated wiring.
- **No unverified wiring** is used for measurements (#12 out of scope), and there are no automated voltage settings.

## 10. Live transport and qualification (#34)

- **`SMBusTransport`** (`adapters/smbus_transport.py`, the `[ina260]` extra):
  - byte-swaps the INA260's big-endian registers over SMBus words;
  - verifies that the configuration took effect by reading it back (`DeviceMismatch` otherwise);
  - waits one conversion period before `t0`, then paces reads to the schedule and times each one;
  - maps kernel errors onto the contract: `ETIMEDOUT`/`EAGAIN`/`EBUSY` → `TransportTimeout`; remote I/O, no device, or I/O error → `TransportDisconnected`; a missing bus → disconnected; missing permission → `ConfigInvalid` ("join the i2c group").

  It opens only the commissioned bus and talks only to the commissioned address.
- **Measure command:** `source: "ina260"` runs a real acquisition. The device connection and calibration come from the commissioned instrument (`resources_instruments.connection` and `calibration`, which `ManifestSpec` merges into the spec); a manifest cannot supply them. The native recording is returned for sealing as `native_samples`. This gives the agent's `--measure` mode INA260 support on the Pi.
- **Qualification:** follow the procedure in [`INA260_QUALIFICATION.md`](INA260_QUALIFICATION.md) with `scripts/ina260_bench.py`: `probe`, a `measure` reference check, timing, and a `disconnect-drill`, each writing a qualification record.
- **Still needs the hardware:** running that procedure on the Pi (the reference comparison, timing, and the disconnect drill) and recording the calibration.

## Open decisions

- Whether a recoverable disconnect (reattach within the window) should be a `partial` acquisition with a gap rather than `failed`. v1.0.0 treats any disconnect as `failed`; #34 decides with hardware evidence.
- The gap factor (1.5 × median interval) and the read-latency threshold (0.5 × period) are v1.0.0 defaults; commissioning may tune them per instrument.
