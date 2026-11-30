#!/usr/bin/env python3
"""Validate v0.1 manifest and run-record examples, including two-layer plugin validation.

Layer 1: the manifest validates against manifest.schema.json (spine + envelope).
Layer 2: each workload/instrument `config` validates against the plugin schema
registered for its (slot, kind, schema_version) under plugins/. An unknown kind or
version is rejected, exactly as the control plane must reject it at submission.

Run records validate against run_record.schema.json (which refs result, environment,
and capability_descriptor). Files whose name contains 'invalid' are expected to fail.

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


def load(path):
    return json.loads(path.read_text())


def build():
    schemas = {}
    for path in list(HERE.glob("*.schema.json")) + list((HERE / "plugins").glob("*.schema.json")):
        s = load(path)
        schemas[s["$id"]] = s
    registry = Registry().with_resources(
        [(sid, Resource.from_contents(s)) for sid, s in schemas.items()]
    )
    plugins = {}
    for s in schemas.values():
        xp = s.get("x-plugin")
        if xp:
            plugins[(xp["slot"], xp["kind"], xp["schema_version"])] = s
    return schemas, registry, plugins


def validator_for(schemas, registry, name):
    return Draft202012Validator(schemas[f"https://verdeflow.org/schemas/v0.1/{name}"], registry=registry)


def validate_manifest(doc, manifest_v, registry, schemas, plugins):
    errors = [f"spine: {e.message}" for e in manifest_v.iter_errors(doc)]
    if errors:
        return errors  # envelope broken; skip layer 2
    blocks = []
    if "workload" in doc:
        blocks.append(("workload", doc["workload"]))
    for inst in doc.get("measurement", {}).get("instruments", []):
        blocks.append(("instrument", inst))
    for slot, block in blocks:
        key = (slot, block.get("kind"), block.get("schema_version"))
        schema = plugins.get(key)
        if schema is None:
            errors.append(f"plugin: no registered {slot} schema for kind={block.get('kind')} v{block.get('schema_version')}")
            continue
        pv = Draft202012Validator(schema, registry=registry)
        for e in pv.iter_errors(block.get("config", {})):
            errors.append(f"plugin {key[1]}.config: {e.message}")
    return errors


def main():
    schemas, registry, plugins = build()
    manifest_v = validator_for(schemas, registry, "manifest.schema.json")
    run_v = validator_for(schemas, registry, "run_record.schema.json")

    cases = []
    for path in sorted((HERE / "examples").glob("manifest_*.json")):
        cases.append((path, "manifest"))
    for path in sorted((HERE / "examples").glob("run_record_*.json")):
        cases.append((path, "run_record"))

    failures = 0
    for path, kind in cases:
        doc = load(path)
        if kind == "manifest":
            errors = validate_manifest(doc, manifest_v, registry, schemas, plugins)
        else:
            errors = [e.message for e in run_v.iter_errors(doc)]
        expect_invalid = "invalid" in path.name
        passed = (bool(errors) == expect_invalid)
        tag = "ok  " if passed else "FAIL"
        note = " (correctly rejected)" if expect_invalid and errors else ""
        print(f"{tag} {path.name}{note}")
        if not passed:
            failures += 1
            for e in errors[:6]:
                print(f"     {e}")
            if expect_invalid and not errors:
                print("     expected rejection but document validated")

    print(f"\nregistered plugins: {sorted(k for _, k, _ in plugins.keys())}")
    print(f"{len(cases) - failures}/{len(cases)} contract examples behaved as expected")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
