#!/bin/bash
# Build the optional terminal without relinking the Keychain-owning worker.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
dest=${1:-"$PWD/.build/Node"}
mkdir -p "$dest" .build/modules
xcrun swiftc -swift-version 5 -parse-as-library -Osize -whole-module-optimization \
  -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0" \
  -Xlinker -dead_strip Mac/App/WorkerPackage.swift Mac/Node/NodePreferences.swift Mac/Terminal/*.swift -o "$dest/personos"
codesign --force --timestamp=none --sign "${PERSONOS_SIGN_IDENTITY:--}" "$dest/personos"
