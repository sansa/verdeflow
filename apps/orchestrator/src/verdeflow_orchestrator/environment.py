"""Capture an observed environment fingerprint for a participant role
(environment.schema.json). Values we can read locally are measured; the rest are
recorded unknown rather than guessed."""
import platform


def _fact(value, provenance="measured"):
    if value in (None, ""):
        return {"value": None, "provenance": "unknown"}
    return {"value": value, "provenance": provenance}


def capture_environment(role: str, captured_at_utc: str) -> dict:
    return {
        "schema_version": "0.1.0",
        "role": role,
        "captured_at_utc": captured_at_utc,
        "hardware": {
            "device_model": _fact(platform.node()),
            "machine": _fact(platform.machine()),
            "cpu_model": _fact(platform.processor()),
        },
        "os": {
            "name": _fact(platform.system()),
            "version": _fact(platform.release()),
            "kernel": _fact(platform.version()),
        },
        "runtime": {
            "languages": [{"name": "python", "version": _fact(platform.python_version())}],
        },
        "conditions": {
            # Governor and clock source are not reliably readable here; left unknown.
            "cpu_governor": _fact(None),
            "clock_source": _fact(None),
        },
    }
