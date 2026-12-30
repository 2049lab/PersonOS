#!/bin/bash
set -euo pipefail
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
umask 077
backend=${PERSONOS_BACKEND:-}
if [[ -n "$backend" ]]; then
    if [[ ! -f "$backend/backend/app/server.py" || ! -x "$backend/.venv/bin/python" ]]; then
        echo "PERSONOS_BACKEND must contain backend/app/server.py and .venv/bin/python. See Cloud/README.md." >&2
        exit 2
    fi
    backend=$(cd -- "$backend" && pwd -P)
fi
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library *.swift ../Link/ContextTags.swift Tests/CloudCheck.swift Tests/OfflineCheck.swift -o "$tmp/CloudCheck"
env -i PATH="/usr/bin:/bin" HOME="$tmp" PERSONOS_HOME="$tmp/offline" "$tmp/CloudCheck"
if [[ -z "$backend" ]]; then
    echo "Optional integration skipped. Set PERSONOS_BACKEND to a compatible checkout to include it."
    exit 0
fi
env -i PATH="/usr/bin:/bin" HOME="$tmp" PERSONOS_HOME="$tmp" CONTEXT_DATA_DIR="$tmp/data" \
    "$backend/.venv/bin/python" -IB Tests/serve.py "$backend/backend" "$tmp"
