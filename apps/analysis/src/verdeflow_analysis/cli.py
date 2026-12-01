"""Command-line entry point: canonical sample file in, energy result out.

Inputs are opened read-only and size-bounded, and the sample document is parsed
as data only (never executed). CPU/memory limits are enforced by the container
the worker runs in (see README).
"""
import argparse
import hashlib
import json
import os
import sys

from .analyze import analyze, output_digest

MAX_INPUT_BYTES = 64 * 1024 * 1024


def _read_readonly(path: str) -> bytes:
    size = os.path.getsize(path)
    if size > MAX_INPUT_BYTES:
        raise SystemExit(f"input exceeds {MAX_INPUT_BYTES} bytes")
    with open(path, "rb") as handle:
        return handle.read()


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Compute a v0.1 energy result from canonical samples.")
    parser.add_argument("samples", help="path to a canonical sample JSON document")
    parser.add_argument("--run-id", required=True)
    parser.add_argument("--attempt-id", required=True)
    parser.add_argument("--window-s", type=float, default=None, help="intended measurement window in seconds")
    parser.add_argument("--canonical-artifact-digest", default=None,
                        help="digest of the sealed canonical-samples artifact, recorded in provenance")
    parser.add_argument("--window-start-s", type=float, default=None,
                        help="start of the coordinated measured window, seconds since the stream t0")
    parser.add_argument("--window-end-s", type=float, default=None,
                        help="end of the coordinated measured window, seconds since the stream t0")
    parser.add_argument("--acquisition", default=None,
                        help="path to the collector's acquisition verdict JSON ({outcome, flags, failure}); caps the outcome")
    args = parser.parse_args(argv)

    raw = _read_readonly(args.samples)
    doc = json.loads(raw)
    input_digest = "sha256:" + hashlib.sha256(raw).hexdigest()

    result = analyze(
        doc,
        run_id=args.run_id,
        attempt_id=args.attempt_id,
        window_s=args.window_s,
        raw_artifact_digests=[input_digest],
        canonical_artifact_digest=args.canonical_artifact_digest,
        acquisition=json.loads(_read_readonly(args.acquisition)) if args.acquisition else None,
        window_offsets=(args.window_start_s, args.window_end_s)
        if args.window_start_s is not None and args.window_end_s is not None else None,
    )
    json.dump({"result": result, "output_digest": output_digest(result)}, sys.stdout, indent=2)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
