#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library *.swift ../Cloud/*.swift ../Link/ContextTags.swift Tests/AppleCheck.swift -o "$tmp/AppleCheck"
PERSONOS_HOME="$tmp" "$tmp/AppleCheck"
