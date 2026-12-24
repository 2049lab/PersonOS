#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
backend=${PERSONOS_BACKEND:-"$PWD/../../personos-context-backend"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library *.swift ../Link/ContextTags.swift Tests/CloudCheck.swift -o "$tmp/CloudCheck"
env -i PATH="/usr/bin:/bin" HOME="$tmp" PERSONOS_HOME="$tmp" CONTEXT_DATA_DIR="$tmp/data" \
    "$backend/.venv/bin/python" -IB Tests/serve.py "$backend/backend" "$tmp"
