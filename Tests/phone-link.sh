#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
mkdir -p .build/link
xcrun swiftc -swift-version 5 -parse-as-library Link/*.swift Mac/Access/LinkListener.swift Tests/PhoneLink.swift -o .build/link/fixture
exec .build/link/fixture "$@"
