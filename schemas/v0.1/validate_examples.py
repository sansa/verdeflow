#!/usr/bin/env python3
"""Validate the v0.1 worked-trace examples against the protocol schemas.

Validates each examples/*.samples.json against canonical_sample.schema.json and
each examples/*.result.json against result.schema.json, resolving the cross-schema
$ref from result to capability_descriptor. Exits non-zero on any failure.

Requires: pip install jsonschema
"""
import json
import pathlib
import sys

try:
    from jsonschema import Draft202012Validator
    from referencing import Registry, Resource
except ImportError as exc:  # pragma: no cover
    print(f"missing dependency: {exc}. Run: pip install jsonschema", file=sys.stderr)
    sys.exit(2)

HERE = pathlib.Path(__file__).parent
SCHEMA_FILES = [
    "capability_descriptor.schema.json",
    "canonical_sample.schema.json",
    "result.schema.json",
]


def load(path):
    return json.loads(path.read_text())


def main():
    schemas = {name: load(HERE / name) for name in SCHEMA_FILES}
    registry = Registry().with_resources(
        [(s["$id"], Resource.from_contents(s)) for s in schemas.values()]
    )
    sample_validator = Draft202012Validator(schemas["canonical_sample.schema.json"], registry=registry)
    result_validator = Draft202012Validator(schemas["result.schema.json"], registry=registry)

    cases = []
    for path in sorted((HERE / "examples").glob("*.samples.json")):
        cases.append((path, sample_validator))
    for path in sorted((HERE / "examples").glob("*.result.json")):
        cases.append((path, result_validator))

    if not cases:
        print("no example files found", file=sys.stderr)
        return 1

    failures = 0
    for path, validator in cases:
        errors = sorted(validator.iter_errors(load(path)), key=lambda e: e.path)
        if errors:
            failures += 1
            print(f"FAIL {path.name}")
            for err in errors:
                loc = "/".join(str(p) for p in err.path) or "<root>"
                print(f"     {loc}: {err.message}")
        else:
            print(f"ok   {path.name}")

    print(f"\n{len(cases) - failures}/{len(cases)} examples valid")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
