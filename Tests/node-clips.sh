#!/bin/bash
# Isolated libraries and synthetic loopback RPCs. No external connection,
# pairing, Keychain access or login item.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source Scripts/hub-sources.sh
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
runtime=${1:-"$PWD/.build/Inbox/Resources/Runtime/Archive"}
[[ -x "$runtime/bin/python3.11" ]] || { echo 'Build the inbox or pass its Archive runtime directory.' >&2; exit 1; }
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/node-clips.XXXXXXXX")
trap '/usr/bin/find "$stage" -depth -delete' EXIT
mkdir -p "$stage/Resources/Runtime" "$stage/Resources/Kristal" "$stage/home" "$stage/tmp"
ln -s "$(cd "$runtime" && pwd)" "$stage/Resources/Runtime/Archive"
cp Mac/Kristal/archive.py "$stage/Resources/Kristal/"
export PERSONOS_HOME="$stage/fixture"
sources=("${hub_sources[@]}" Mac/Shared/*.swift Mac/Insights/*.swift Mac/Access/*.swift Mac/App/*.swift
         Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift Tests/NodeClipCheck.swift Tests/ClipTransportCheck.swift)
for file in Mac/Node/*.swift; do
    if [[ $file == Mac/Node/NodeMain.swift ]]; then
        sed 's/^@main //' "$file" > "$stage/NodeMain.swift"
        sources+=("$stage/NodeMain.swift")
    else
        sources+=("$file")
    fi
done
TMPDIR="$stage/tmp/" xcrun swiftc -swift-version 5 -D PERSONOS_NODE -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0" \
    -whole-module-optimization -num-threads 4 -Onone -framework AVKit -framework Photos -framework PhotosUI -parse-as-library "${sources[@]}" -o "$stage/check"
export HOME="$stage/home" CFFIXED_USER_HOME="$stage/home" TMPDIR="$stage/tmp/"
"$stage/check"
"$stage/check" clips status --json | python3 -c '
import json,sys
data = json.load(sys.stdin)
assert data["enabled"] and data["scope"] == "new" and data["sync"]["errors"] == 1
assert data["sync"]["pending"] == 1 and data["sync"]["confirmed"] == 0
'
"$stage/check" status --json | python3 -c '
import json,sys
data = json.load(sys.stdin)
assert data["clipScope"] == "new" and data["sync"]["pending"] == data["sync"]["failures"] == 1
assert data["sync"]["sources"]["clips"]["rejected"] == 1
'
echo 'PASS · CLI status reports scope, pending clips and errors without opening credentials'
PERSONOS_HOME="$stage/transport" "$stage/check" --clip-transport
