#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
umask 077
mkdir -p .build
root=$(mktemp -d "$PWD/.build/worker-recovery.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
export HOME="$root/home" PERSONOS_HOME="$root/home" CFFIXED_USER_HOME="$root/home" TMPDIR="$root/tmp/"
mkdir -p "$HOME" "$TMPDIR" "$root/Resources/Kristal" "$root/Resources/Runtime/Archive/bin"
ln -s "$(command -v python3.11)" "$root/Resources/Runtime/Archive/bin/python3.11"
cat > "$root/Resources/Kristal/archive.py" <<'PY'
import json, os, sys, time
from pathlib import Path
root = Path.home()
for raw in sys.stdin.buffer:
    req = json.loads(raw)
    mode = (root / "scenario").read_text()
    counter = root / mode
    n = int(counter.read_text()) + 1 if counter.exists() else 1
    counter.write_text(str(n))
    if mode == "exit" and n == 1 or mode in {"permanent", "write", "delete", "migrate"}:
        print("private-stderr-never-copy", file=sys.stderr)
        os._exit(23)
    if mode == "partial" and n == 1:
        print('{"secret":"private-incomplete', end="", flush=True)
        os._exit(5)
    if mode == "slow" and n == 1:
        time.sleep(5)
    if mode == "changed":
        print(json.dumps(dict(error="private-revision", revisionChanged=True)), flush=True)
    elif mode == "bad":
        print("private-malformed", flush=True)
    elif mode == "error":
        print(json.dumps(dict(error="private-message")), flush=True)
    else:
        print(json.dumps(dict(rows=[],revision=req.get("revision","ok"))), flush=True)
PY
xcrun swiftc -j 2 -swift-version 5 -parse-as-library Mac/Shared/*.swift Link/ContextTags.swift Tests/CheckFailure.swift Tests/WorkerRecovery.swift -o "$root/test"
"$root/test"
