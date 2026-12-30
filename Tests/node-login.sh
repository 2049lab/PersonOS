#!/bin/bash
# The test executable has no production NodeLogin or launchctl implementation.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/modules
stage=$(mktemp -d "$PWD/.build/login-test.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
export TMPDIR="$stage" PERSONOS_HOME="$stage/home"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path .build/modules \
    Mac/Node/{NodeInstallation,NodeLoginJob}.swift Tests/NodeLoginCheck.swift -o "$stage/check"
"$stage/check"
