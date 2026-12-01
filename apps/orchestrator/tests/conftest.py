import pathlib
import sys

APPS = pathlib.Path(__file__).resolve().parents[2]
# The orchestrator reuses the sibling collector and analysis packages.
for pkg in ("orchestrator", "collector", "analysis"):
    sys.path.insert(0, str(APPS / pkg / "src"))
