#!/usr/bin/env python3
"""INA260 bench tool for qualification on the acquisition host (issue #34).
Follow doc/protocol/INA260_QUALIFICATION.md. Run on the Pi as a member of the
`i2c` group (never as root), from a checkout with the collector's [ina260] extra:

    pip install -e 'apps/collector[ina260]' -e apps/analysis
    PYTHONPATH=apps/collector/src:apps/analysis/src python3 apps/collector/scripts/ina260_bench.py probe
    ... measure --seconds 30 --rate 100 --ref-voltage 5.08 --ref-current 0.62 --tolerance-pct 2 --out step2.json
    ... disconnect-drill --seconds 30 --out step4.json

It only opens the given bus and talks only to the given address.
"""
import argparse
import json
import sys

from verdeflow_collector.adapters import INA260Adapter, INA260Config, INA260Target, run_acquisition
from verdeflow_collector.adapters.ina260 import DIE_ID, MANUFACTURER_ID
from verdeflow_collector.adapters.qualification import compare, record, summarize
from verdeflow_collector.adapters.smbus_transport import SMBusTransport


def parse_address(text: str) -> int:
    return int(text, 16) if text.lower().startswith("0x") else int(text)


def acquire(args):
    target = INA260Target(i2c_bus=args.bus, address=args.address, channel_ref=args.channel_ref)
    config = INA260Config(sample_rate_hz=args.rate, duration_s=args.seconds, averaging=args.averaging,
                          bus_conversion_time_us=args.conversion_us, current_conversion_time_us=args.conversion_us)
    return run_acquisition(INA260Adapter(SMBusTransport(args.bus, args.address), target), config)


def print_summary(summary):
    a = summary["acquisition"]
    print(f"acquisition: {a['outcome']}  readings={summary['readings']}  errors={summary['errors']}  "
          f"coverage={a['coverage_fraction']}  flags={a['flags']}  failure={a['failure']}")
    for key, unit in (("voltage_v", "V"), ("current_a", "A"), ("power_w", "W")):
        s = summary[key]
        if s["mean"] is not None:
            print(f"  {key:10} mean {s['mean']:.5f} {unit}  stdev {s['stdev']:.5f}  min {s['min']:.5f}  max {s['max']:.5f}")
    print(f"  rate: requested {summary['requested_rate_hz']} Hz, achieved {summary['achieved_rate_hz']}")
    print(f"  interval s: {summary['interval_s']}   read latency s: {summary['latency_s']}")


def write(path, document):
    if path:
        with open(path, "w") as handle:
            json.dump(document, handle, indent=2)
        print(f"wrote {path}")


def cmd_probe(args) -> int:
    transport = SMBusTransport(args.bus, args.address)
    try:
        identity = transport.read_identity()
    finally:
        transport.close()
    ok = identity["manufacturer_id"] == MANUFACTURER_ID and identity["die_id"] == DIE_ID
    print(f"i2c-{args.bus} @0x{args.address:02x}: manufacturer 0x{identity['manufacturer_id']:04x}, "
          f"die 0x{identity['die_id']:04x}, config 0x{identity['config']:04x} -> {'INA260' if ok else 'NOT an INA260'}"
          f" (driver {transport.driver})")
    return 0 if ok else 1


def cmd_measure(args) -> int:
    bundle = acquire(args)
    summary = summarize(bundle)
    print_summary(summary)
    reference = {"voltage_v": args.ref_voltage, "current_a": args.ref_current, "power_w": args.ref_power,
                 "instrument": args.ref_instrument}
    verdict = None
    if any(reference[k] is not None for k in ("voltage_v", "current_a", "power_w")):
        verdict = compare(summary, reference, args.tolerance_pct)
        for quantity, check in verdict["checks"].items():
            print(f"  {quantity:10} ref {check['reference']}  measured {check['measured']:.5f}  "
                  f"error {check['error_pct']:+.3f}%  {'PASS' if check['pass'] else 'FAIL'}")
        print(f"verdict: {'PASS' if verdict['pass'] else 'FAIL'} (tolerance ±{args.tolerance_pct}%)")
    write(args.out, record(bundle, summary, step=args.step or "reference_check", operator=args.operator,
                           reference=reference, verdict=verdict, notes=args.notes))
    return 0 if verdict is None or verdict["pass"] else 1


def cmd_disconnect_drill(args) -> int:
    print(f"Acquiring for {args.seconds} s. UNPLUG the INA260 (or its SDA/SCL) partway through, then wait.")
    if not args.no_prompt:
        input("Press Enter to start... ")
    failed = acquire(args)
    summary = summarize(failed)
    print_summary(summary)
    explicit = failed["acquisition"]["outcome"] == "failed" and (failed["acquisition"]["failure"] or {}).get("kind") in (
        "disconnect", "timeout")
    print(f"disconnect recorded explicitly: {'YES' if explicit else 'NO'}")
    if not args.no_prompt:
        input("Now REATTACH the INA260 and press Enter... ")
    recovered = acquire(argparse.Namespace(**{**vars(args), "seconds": min(args.seconds, 5)}))
    recovery = summarize(recovered)
    print_summary(recovery)
    ok = explicit and recovered["acquisition"]["outcome"] == "success"
    print(f"drill: {'PASS' if ok else 'FAIL'} (explicit failure while unplugged, clean acquisition after reattach)")
    write(args.out, {"disconnect": record(failed, summary, step="disconnect", operator=args.operator, notes=args.notes),
                     "reattach": record(recovered, recovery, step="reattach", operator=args.operator),
                     "pass": ok})
    return 0 if ok else 1


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="INA260 qualification bench tool (#34)")
    parser.add_argument("--bus", type=int, default=1, help="I2C bus number (default 1: /dev/i2c-1)")
    parser.add_argument("--address", type=parse_address, default=0x40, help="7-bit address, 0x40-0x4F (default 0x40)")
    parser.add_argument("--channel-ref", default=None, help="commissioned channel, e.g. reg:channel/pi5-dc-main")
    parser.add_argument("--operator", default=None)
    parser.add_argument("--notes", default=None)
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("probe", help="read the device identity and configuration")

    for name in ("measure", "disconnect-drill"):
        p = sub.add_parser(name)
        p.add_argument("--seconds", type=float, default=30.0)
        p.add_argument("--rate", type=float, default=100.0)
        p.add_argument("--averaging", type=int, default=1)
        p.add_argument("--conversion-us", type=int, default=1100)
        p.add_argument("--out", default=None, help="write the qualification record (JSON) here")
        if name == "measure":
            p.add_argument("--step", default=None, help="procedure step name recorded in the record")
            p.add_argument("--ref-voltage", type=float, default=None, help="reference DMM voltage (V)")
            p.add_argument("--ref-current", type=float, default=None, help="reference DMM current (A)")
            p.add_argument("--ref-power", type=float, default=None, help="reference power (W)")
            p.add_argument("--ref-instrument", default=None, help="reference instrument model / id")
            p.add_argument("--tolerance-pct", type=float, default=2.0)
        else:
            p.add_argument("--no-prompt", action="store_true")

    args = parser.parse_args(argv)
    if not 0x40 <= args.address <= 0x4F:
        parser.error("address must be 0x40-0x4F")
    return {"probe": cmd_probe, "measure": cmd_measure, "disconnect-drill": cmd_disconnect_drill}[args.command](args)


if __name__ == "__main__":
    sys.exit(main())
