#!/usr/bin/env python3
"""Measure real Intel RAPL package energy, idle and under a generated CPU load,
and analyze both with the same path the control plane's "Run now" uses
(RaplSource -> bundle -> analyze). A quick check that the counter is readable,
advancing, and responds to load on a Linux/Intel host.

RAPL is a hardware energy counter, but VerdeFlow classes it software_estimated:
it is not a commissioned physical meter. It covers the whole CPU package (or the
chosen zone), not a single process.

Usage (from the repo root, in a venv with both packages on PYTHONPATH):
    PYTHONPATH=apps/collector/src:apps/analysis/src python apps/collector/scripts/rapl_demo.py \
        [--zone /sys/class/powercap/intel-rapl:0] [--seconds 5] [--workers 4] [--rate 5] [--json]

Exit codes: 0 both phases valid; 1 a phase was not valid; 2 RAPL unavailable.
"""
import argparse
import json
import os
import subprocess
import sys

from verdeflow_analysis import analyze
from verdeflow_collector import RaplSource, bundle

BUSY = "x=0\nwhile True: x = (x*x + 1) % 2147483647"
PERMISSION_HINT = ("grant read access, e.g. `sudo chmod a+r {zone}/energy_uj` "
                   "(non-persistent; see doc/RUNNING_EXPERIMENTS.md, RAPL permission)")


def read_text(path):
    try:
        with open(path) as handle:
            return handle.read().strip()
    except OSError:
        return None


def check_zone(zone):
    """Return (zone name, wrap modulus in uJ or None), or exit 2 with a hint."""
    energy_file = os.path.join(zone, "energy_uj")
    if not os.path.exists(energy_file):
        print(f"RAPL zone not found: {energy_file} (Linux on Intel only)", file=sys.stderr)
        raise SystemExit(2)
    if read_text(energy_file) is None:
        print(f"cannot read {energy_file}: {PERMISSION_HINT.format(zone=zone)}", file=sys.stderr)
        raise SystemExit(2)
    max_range = read_text(os.path.join(zone, "max_energy_range_uj"))
    return read_text(os.path.join(zone, "name")) or "?", int(max_range) if max_range else None


def measure(zone, wrap_uj, seconds, rate, phase):
    source = RaplSource(zone_path=zone, wrap_modulus=wrap_uj)
    readings = source.acquire(duration_s=seconds, sample_rate_hz=rate)
    b = bundle(source, readings)
    result = analyze(b["canonical_samples"], run_id="rapl-demo", attempt_id=phase,
                     window_s=seconds, canonical_artifact_digest=b["canonical_digest"])
    return {
        "phase": phase,
        "measurement_outcome": result["measurement_outcome"],
        "measurement_class": result["measurement_class"],
        "gross_energy_j": result["gross_energy_j"],
        "avg_power_w": (result["gross_energy_j"] / seconds) if result["gross_energy_j"] is not None else None,
        "coverage": result.get("coverage"),
        "samples": len(readings),
    }


def under_load(workers, fn):
    procs = [subprocess.Popen([sys.executable, "-c", BUSY]) for _ in range(workers)]
    try:
        return fn()
    finally:
        for p in procs:
            p.terminate()
        for p in procs:
            p.wait()


def fmt(value, spec):
    return "n/a" if value is None else format(value, spec)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--zone", default="/sys/class/powercap/intel-rapl:0", help="powercap zone directory")
    parser.add_argument("--seconds", type=float, default=5.0, help="window per phase")
    parser.add_argument("--workers", type=int, default=min(4, os.cpu_count() or 4), help="busy-loop processes for the load phase")
    parser.add_argument("--rate", type=float, default=5.0, help="sample rate (Hz)")
    parser.add_argument("--json", action="store_true", help="print results as JSON")
    args = parser.parse_args()

    name, wrap_uj = check_zone(args.zone)
    idle = measure(args.zone, wrap_uj, args.seconds, args.rate, "idle")
    load = under_load(args.workers, lambda: measure(args.zone, wrap_uj, args.seconds, args.rate,
                                                     f"load x{args.workers}"))
    phases = [idle, load]

    if args.json:
        json.dump({"zone": args.zone, "zone_name": name, "window_s": args.seconds, "phases": phases},
                  sys.stdout, indent=2)
        print()
    else:
        print(f"zone={args.zone} ({name}) window={args.seconds:g}s rate={args.rate:g}Hz")
        print(f"{'phase':<10} {'outcome':<8} {'class':<19} {'energy_J':>9} {'avg_W':>7} {'coverage':>8}")
        for p in phases:
            cov = p["coverage"] or {}
            cov_s = fmt(cov.get("fraction"), ".2f") if cov.get("known") else "unknown"
            print(f"{p['phase']:<10} {p['measurement_outcome']:<8} {p['measurement_class']:<19} "
                  f"{fmt(p['gross_energy_j'], '.3f'):>9} {fmt(p['avg_power_w'], '.2f'):>7} {cov_s:>8}")
        if idle["avg_power_w"] and load["avg_power_w"] is not None:
            print(f"load/idle power ratio: {load['avg_power_w'] / idle['avg_power_w']:.1f}x")

    return 0 if all(p["measurement_outcome"] == "valid" for p in phases) else 1


if __name__ == "__main__":
    raise SystemExit(main())
