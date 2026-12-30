"""A local-only job that stays busy until the desktop locks or exits."""
import json
import signal
import sys
from pathlib import Path

request = json.loads(sys.stdin.readline())
folder = Path(request["support"])
assert folder.parent.name.startswith("smoke.") and folder.name == "library"
assert request["action"] == "index" and "apiKey" not in request


def stop(*_):
    (folder / "lease-stopped").touch()
    raise SystemExit(0)


signal.signal(signal.SIGTERM, stop)
(folder / "lease-running").touch()
# A closed input pipe also ends the test if the parent disappears.
sys.stdin.read()
stop()
