"""Run with a built personos-node and its terminal, without a network or credentials."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

from terminal import Screen


def exercise(root: Path, folder: Path) -> None:
    node = folder / "Node"
    node.mkdir()
    env = dict(HOME=str(folder), CFFIXED_USER_HOME=str(folder), PERSONOS_HOME=str(folder),
               PATH=os.defpath, LANG="en_US.UTF-8", TERM="xterm-256color", NO_COLOR="1")

    def write(name: str, value: dict) -> None:
        (node / name).write_text(json.dumps(value))

    def status(*args: str) -> str:
        return subprocess.check_output([root / "personos-node", "status", *args], env=env, text=True)

    key = str(uuid.uuid4()).upper()
    write("role.json", dict(mode="node", devices=0))
    config = dict(host="example.local", sources=["codex"], interval="5m", connections=["wechat"],
                  folders=[dict(id=key, path=str(folder / "fixture"), enabled=True, exclude=[])])
    write("node.json", config)
    counts = dict(eligible=3, staged=1, rejected=1, skipped=1)
    report = dict(lastPass=789000000, delivered=10, pending=1, failures=2, connected=True,
                  sources=dict(codex=counts, wechat=counts), folders={key: dict(counts, pending=0, delivered=5)})
    write("status.json", report)
    text = status()
    assert "needs attention" in text and "·  sent" not in text, text
    assert "codex" in text and "wechat" in text and key[:8] in text, text
    report.pop("connected")
    report["failures"] = 0
    counts["rejected"] = 0
    write("status.json", report)
    text = status()
    assert "pending" in text and "no changes" not in text, text
    report["pending"] = 0
    report["transfers"] = {"wechat": dict(sent=0, pending=0, more=True)}
    write("status.json", report)
    assert "scan continues" in status()
    assert json.loads(status("--json"))["sync"]["transfers"]["wechat"]["more"]
    report["hostHash"] = hashlib.sha256(config["host"].encode()).hexdigest()
    write("status.json", report)
    assert json.loads(status("--json"))["sync"]["delivered"] == 10
    write("node.json", dict(config, host="another.local"))
    assert json.loads(status("--json"))["sync"]["delivered"] == 0
    print("PASS · partial delivery, pending work, per-source counters and pagination")

    write("node.json", dict(host="example.local", sources=[], interval="5m", clips="new"))
    report.update(pending=2, failures=1, sources={"clips": dict(counts, rejected=1)},
                  transfers={"clips": dict(sent=1, pending=2, more=False)})
    write("status.json", report)
    screen = Screen(root / "personos", env, "tui")
    try:
        screen.expect("Browser clips")
        screen.press(b"\r", "Manual clips")
        screen.press(b"3", "Needs attention")
        screen.finish()
    finally:
        screen.close()
    print("PASS · clips-only dashboard shows a source and flags mixed outcomes")
    write("node.json", dict(host="another.local", sources=[], interval="5m", clips="new"))
    clips = json.loads(subprocess.check_output([root / "personos-node", "clips", "status", "--json"], env=env))
    assert "sync" not in clips
    (node / "role.json").unlink()
    screen = Screen(root / "personos", env, "tui")
    try:
        screen.expect("personos pair")
        screen.press(b"\r", "Host address")
        screen.press(b"example.local\r", "Choose agents")
        screen.press(b"\r", "Scan interval")
        screen.press(b"\r", "No agent sessions")
        screen.press(b"\x1b", "personos pair")
        screen.finish()
    finally:
        screen.close()
    print("PASS · a new destination has no stale receipts and pairing does not require conversations")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as home:
        exercise(Path(sys.argv[1]).resolve(), Path(home))
