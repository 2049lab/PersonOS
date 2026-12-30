"""Exercise a staged helper without contacting a host, launchd, or a user's library."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

contents = Path(sys.argv[1]).resolve(strict=True) / "Contents"
worker = contents / "Helpers/personos-node"
assert not (contents / "Helpers/personos").exists()
for asset in ("Helpers/agentsview-reader", "Resources/Kristal/archive.py", "Resources/Kristal/story_sources.py",
              "Resources/Kristal/node_connections.py", "Resources/Browser/reader.html"):
    assert (contents / asset).is_file(), asset
subprocess.run(["/usr/bin/codesign", "--verify", "--strict", '-R=identifier "com.personos.node"', worker],
               check=True, timeout=20)

with tempfile.TemporaryDirectory(prefix="Bundled Node ") as tmp:
    environment = dict(HOME=tmp, CFFIXED_USER_HOME=tmp, PERSONOS_HOME=tmp, PATH="/usr/bin:/bin", LANG="en_US.UTF-8")
    root = Path(tmp) / "Node"

    def run(*args, success=True):
        response = subprocess.run([worker, *args], cwd=tmp, env=environment, stdin=subprocess.DEVNULL,
                                  capture_output=True, text=True, timeout=15)
        assert (response.returncode == 0) == success, args
        return response.stdout

    blank = json.loads(run("manage", "status"))
    assert blank["mode"] == "unpaired" and not blank["enabled"] and not blank["loaded"]
    assert not root.exists(), "status created a profile"
    root.mkdir()
    (root / "identity").write_text("AABBCCDD-1111-2222-3333-444455556666")
    (root / "role.json").write_text(json.dumps(dict(mode="node", devices=0)))
    (root / "node.json").write_text(json.dumps(dict(host="inbox.example.ts.net", interval="30m", sources=["codex"])))
    (root / "status.json").write_text(json.dumps(dict(sources={}, delivered=4, pending=2, failures=1, lastPass=1234)))
    (root / "pending").write_text("unacknowledged")
    before = {file: file.read_bytes() for file in root.iterdir()}
    state = json.loads(run("manage", "status"))
    assert state["ownership"] == "none" and state["intervalMinutes"] == 30
    assert state["sync"] == dict(delivered=4, pending=2, failures=1, lastPass=1234)
    assert "AABBCCDD" not in str(state) and "inbox.example" not in str(state)
    assert "Parser        Ready" in run("doctor")
    assert "No active" in run("interfaces")
    for address in ["10.40.0.9", "192.168.1.2", "100.80.1.2", "1.2.3.4", "0.0.0.0", "inbox.local"]:
        run("bind", address, success=False)
        run("accept", "--bind", address, success=False)
    for action in ["pair", "start", "adopt", "stop", "inbox", "forget"]:
        run("manage", action, state["revision"], success=False)
    assert before == {file: file.read_bytes() for file in root.iterdir()}
    print("PASS · embedded Node signature, layout, offline status and isolated mutation refusal")
