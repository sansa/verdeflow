#!/usr/bin/env python3
"""Measure a real CPU workload with the utilization/TDP software estimator and
analyze it. Demonstrates a software_estimated run end to end without hardware.

Usage (from a venv with psutil + both packages on PYTHONPATH):
    PYTHONPATH=apps/collector/src:apps/analysis/src python apps/collector/scripts/estimate_demo.py [--tdp 28] [--seconds 2]
"""
import argparse
import os
import subprocess
import sys

from verdeflow_analysis import analyze
from verdeflow_collector import UtilizationTdpSource, bundle


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--tdp", type=float, default=28.0, help="assumed package TDP (watts)")
    parser.add_argument("--seconds", type=float, default=2.0)
    parser.add_argument("--workers", type=int, default=2)
    args = parser.parse_args()

    cores = os.cpu_count() or 4
    busy = "x=0\nwhile True: x = (x*x + 1) % 2147483647"
    workers = [subprocess.Popen([sys.executable, "-c", busy]) for _ in range(args.workers)]
    try:
        source = UtilizationTdpSource(tdp_w=args.tdp, cores=cores)
        readings = source.acquire(duration_s=args.seconds, sample_rate_hz=5.0, pid=workers[0].pid)
    finally:
        for w in workers:
            w.terminate()
        for w in workers:
            w.wait()

    b = bundle(source, readings, t0_utc="2026-12-01T00:00:00Z")
    result = analyze(b["canonical_samples"], run_id="demo", attempt_id="1", window_s=args.seconds)
    print(f"cores={cores} tdp={args.tdp}W")
    print(f"outcome={result['measurement_outcome']} class={result['measurement_class']} "
          f"gross_energy_j={result['gross_energy_j']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
