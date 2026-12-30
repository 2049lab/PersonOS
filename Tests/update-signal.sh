#!/bin/bash
# Run from a Python environment with the dependencies in Relay/requirements.txt.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
work=$(mktemp -d .build/signals.XXXXXXXX)
trap 'if [[ -n "${pid:-}" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Mac/App/ReleaseSignal.swift Tests/CheckFailure.swift Tests/UpdateSignalCheck.swift -o "$work/client"
"$work/client"
echo 27 > "$work/stable"
echo 24 > "$work/preview"
: > "$work/server.log"
PERSONOS_RELEASE_NOTICES="$work" python3 -IB -m uvicorn --app-dir . Relay.releases:app --port 0 --host 127.0.0.1 \
    --timeout-graceful-shutdown 1 > "$work/server.log" 2>&1 &
pid=$!
for attempt in {1..100}; do
    if grep -q 'Uvicorn running' "$work/server.log"; then break; fi
    kill -0 "$pid" || { cat "$work/server.log"; exit 1; }
    sleep .1
done
port=$(sed -nE 's/.*127\.0\.0\.1:([[:digit:]]+).*/\1/p' "$work/server.log" | head -1)
[[ -n "$port" ]]
"$work/client" "$port" &
client=$!
for attempt in {1..50}; do
    if grep -q 'GET /v1/releases/preview .* 200' "$work/server.log"; then break; fi
    sleep .1
done
grep -q 'GET /v1/releases/preview .* 200' "$work/server.log"
echo 26 > "$work/next"
mv "$work/next" "$work/preview"
for attempt in {1..75}; do
    if ! kill -0 "$client" 2>/dev/null; then wait "$client"; exit $?; fi
    sleep .25
done
kill "$client" 2>/dev/null || true
echo "No release signal received" >&2
exit 1
