#!/bin/bash
# Run the desktop search pipe against a disposable JSONL worker, without Kristal or the app.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/modules
root=$(mktemp -d "$PWD/.build/search-pipe.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
export HOME="$root/home" PERSONOS_HOME="$root/home" CFFIXED_USER_HOME="$root/home" TMPDIR="$root/tmp/"
export PERSONOS_MEDIA="$root/media"
mkdir -p "$HOME" "$TMPDIR" "$PERSONOS_MEDIA" "$root/Resources/Kristal" "$root/Resources/Runtime/Archive/bin"
ln -s "$(command -v python3.11)" "$root/Resources/Runtime/Archive/bin/python3.11"
cat > "$root/Resources/Kristal/original_search.py" <<'PY'
import json, os, signal, sys, time
from pathlib import Path

home = Path.home()
pid = os.getpid()
for line in sys.stdin.buffer:
    request = json.loads(line)
    if request.get("warm"):
        (home / "warm").write_text(str(pid))
        print(json.dumps(dict(ready=True)), flush=True)
        continue
    query = request["query"]
    if query in {"slow", "lock"}:
        def stop(*_):
            # Simulate the encoder finishing its background work on shutdown.
            with (home / "signals").open("a") as stream:
                print(query, file=stream)
            time.sleep(0.7)
            (home / (query + "-stopped")).touch()
            sys.exit(0)
        signal.signal(signal.SIGTERM, stop)
    (home / query).write_text(str(pid))
    if query in {"slow", "lock", "timeout"}:
        time.sleep(4)
    if query == "short":
        for _ in range(400):
            if (home / "release").exists():
                break
            time.sleep(0.01)
    if query == "changed":
        print(json.dumps(dict(error="changed", revisionChanged=True)), flush=True)
    elif query == "rejected":
        print(json.dumps(dict(error="rejected")), flush=True)
    elif query == "malformed":
        print("invalid", flush=True)
    else:
        print(json.dumps(dict(query=query, pid=pid, size=len(request.get("body", "")))), flush=True)
    if query == "stall":
        # Prove that the next request is already writing before cancelling it.
        if sys.stdin.buffer.read(1):
            (home / "writing").touch()
            time.sleep(4)
        break
PY
xcrun swiftc -j 2 -swift-version 5 -parse-as-library -module-cache-path .build/modules \
    Mac/Shared/*.swift Link/ContextTags.swift Mac/App/KristalSearchPipe.swift \
    Tests/CheckFailure.swift Tests/SearchPipeCheck.swift -o "$root/test"
"$root/test"
