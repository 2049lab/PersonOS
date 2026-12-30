#!/bin/bash
# Exercise the shipped parser and outbox without a Keychain, desktop app or server.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
reader=${1:-.build/Node/Helpers/agentsview-reader}
[[ -x "$reader" ]] || { echo 'Build the node or pass its agentsview-reader path.' >&2; exit 1; }
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Helpers"
cp "$reader" "$stage/Helpers/agentsview-reader"
sources=(Mac/Shared/*.swift Mac/Insights/*.swift Mac/Access/*.swift Mac/App/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift
         Widgets/WidgetBridge.swift Mac/Node/{NodeSettings,NodePreferences,NodeAgents,NodeConnections}.swift)
if [[ "${2:-}" == --delivery ]]; then
    sources+=(Mac/Node/{NodeReport,NodeActivity,NodeLogin,NodeMirror,NodeFolders}.swift Tests/NodeDeliveryCheck.swift)
else
    sources+=(Tests/NodeAgentsCheck.swift)
fi
xcrun swiftc -swift-version 5 -D PERSONOS_NODE -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0" \
  -j 4 -framework AVKit -framework Photos -framework PhotosUI -parse-as-library "${sources[@]}" -o "$stage/check"
PERSONOS_HOME="$stage/home" "$stage/check"
