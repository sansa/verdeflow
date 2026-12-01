"""Local command to execute a manifest as a simulated experiment."""
import argparse
import json
import os
import sys

from .orchestrator import orchestrate

MAX_INPUT_BYTES = 8 * 1024 * 1024


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Run a manifest as a simulated experiment.")
    parser.add_argument("manifest", help="path to a v0.1 manifest JSON document")
    parser.add_argument("--repetition-index", type=int, default=0)
    parser.add_argument("--attempt-sequence", type=int, default=1)
    parser.add_argument("--fault", default=None, help="inject a collector fault (disconnect, missing_samples, ...)")
    args = parser.parse_args(argv)

    if os.path.getsize(args.manifest) > MAX_INPUT_BYTES:
        raise SystemExit("manifest too large")
    with open(args.manifest, "rb") as handle:
        manifest = json.loads(handle.read())

    bundle = orchestrate(
        manifest,
        repetition_index=args.repetition_index,
        attempt_sequence=args.attempt_sequence,
        fault=args.fault,
    )
    json.dump(bundle, sys.stdout, indent=2)
    sys.stdout.write("\n")
    record = bundle["run_record"]
    sys.stderr.write(
        f"phases: {'->'.join(bundle['phases'])} | attempt {record['attempt']['state']} | "
        f"measurement {record['measurement_results'][0]['measurement_outcome']}\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
