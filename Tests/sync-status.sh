#!/bin/bash
# Compile both production surfaces, replacing only the Node entry point.
set -euo pipefail
umask 077
cd -P "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .build
run=$(mktemp -d "$PWD/.build/status.XXXXXXXX")
trap 'find "$run" -depth -delete' EXIT
export HOME="$run/home" TMPDIR="$run/tmp/" CFFIXED_USER_HOME="$run/home"
export PERSONOS_HOME="$run/library" PERSONOS_MEDIA="$run/media"
mkdir -p "$HOME" "$TMPDIR" "$PERSONOS_HOME" "$PERSONOS_MEDIA" .build/modules
source Scripts/hub-sources.sh
sed 's/^@main //' Mac/Node/NodeMain.swift > "$run/NodeMain.swift"
sources=("${hub_sources[@]}" Mac/Shared/*.swift Mac/Insights/*.swift Mac/Access/*.swift Mac/App/*.swift
         Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift "$run/NodeMain.swift")
for source in Mac/Node/*.swift; do
    if [[ "$source" != Mac/Node/NodeMain.swift ]]; then sources+=("$source"); fi
done
xcrun --sdk macosx swiftc -Onone -swift-version 5 -j 4 -D PERSONOS_NODE -parse-as-library \
    -framework AVKit -framework Photos -framework PhotosUI -module-cache-path .build/modules \
    -target "$(uname -m)-apple-macosx26.0" "${sources[@]}" Tests/SyncStatusCheck.swift -o "$run/check"
"$run/check"
