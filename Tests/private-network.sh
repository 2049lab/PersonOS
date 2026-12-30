#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/modules
stage=$(mktemp -d "$PWD/.build/network-test.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
export TMPDIR="$stage" PERSONOS_HOME="$stage/home"
unset PERSONOS_TEST_TAILNET
flags=(-swift-version 5 -parse-as-library -module-cache-path .build/modules)
if [[ "${1:-}" == --gateway ]]; then
    source Scripts/hub-sources.sh
    flags+=(-D PERSONOS_NODE -whole-module-optimization -Onone -num-threads 3 -target "$(uname -m)-apple-macosx26.0"
            -framework AVKit -framework Photos -framework PhotosUI)
    sources=("${hub_sources[@]}" Mac/Shared/*.swift Mac/Insights/*.swift Mac/Access/*.swift Mac/App/*.swift
             Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift)
    for source in Mac/Node/*.swift; do
        if [[ "$source" == Mac/Node/NodeMain.swift ]]; then
            sed 's/^@main //' "$source" > "$stage/NodeMain.swift"
            sources+=("$stage/NodeMain.swift")
        else
            sources+=("$source")
        fi
    done
else
    sources=(Link/*.swift Mac/Access/PersonalHost{Network,Interfaces}.swift)
fi
xcrun swiftc "${flags[@]}" "${sources[@]}" Tests/PrivateNetworkCheck.swift -o "$stage/check"
mkdir -p "$stage/home"
HOME="$stage/home" CFFIXED_USER_HOME="$stage/home" "$stage/check"
