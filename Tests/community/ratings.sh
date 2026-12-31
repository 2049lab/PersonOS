#!/bin/bash
# No live requests, app build, or user library.
set -euo pipefail
cd "$(dirname "$0")/../.."
run=$(mktemp -d)
trap 'rm -rf "$run"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Mac/App/HubRatings.swift Tests/HubRatingsChecks.swift -o "$run/ratings"
"$run/ratings"
