#!/bin/bash
# Components are compiled but never launched, installed, signed or paired.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ -e Hub/.git ]] || { echo 'Requires the pinned Hub checkout.' >&2; exit 1; }
source Scripts/hub-sources.sh
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .build
run=$(mktemp -d "$PWD/.build/language-components.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
export HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/"
mkdir -p "$HOME" "$TMPDIR" "$run/keys"
swift=(xcrun --sdk macosx swiftc -j 2 -module-cache-path .build/modules -whole-module-optimization)
objects=(-c -emit-localized-strings -emit-localized-strings-path "$run/keys")
widget=(-parse-as-library -target "$(uname -m)-apple-macosx14.0")
mac=(-swift-version 5 -target "$(uname -m)-apple-macosx26.0")
"${swift[@]}" "${objects[@]}" "${widget[@]}" -swift-version 6 -D PERSONOS_WIDGET_EXTENSION \
    -application-extension Widgets/WidgetBridge.swift Widgets/PersonOSWidget.swift -o "$run/widget.o"
"${swift[@]}" "${objects[@]}" "${widget[@]}" -swift-version 5 -D SAYVER_STANDALONE \
    Mac/App/SayverSyncSettings.swift -o "$run/sayver.o"
"${swift[@]}" "${objects[@]}" "${mac[@]}" Mac/Shared/*.swift Link/ContextTags.swift \
    Mac/App/BrowserExtension.swift Mac/Host/*.swift -o "$run/bridge.o"
python3 -IB Scripts/mac-localizations.py --compiled "$run/keys" --target widget --output "$run/widget"
python3 -IB Scripts/mac-localizations.py --target sayver --output "$run/sayver"
"${swift[@]}" "${mac[@]}" -typecheck -parse-as-library -D PERSONOS_NODE Mac/Node/*.swift \
    Mac/Shared/*.swift Mac/App/*.swift "${hub_sources[@]}" Mac/Insights/*.swift Mac/Access/*.swift \
    Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift
echo 'OK widget, standalone settings, bridge and Node'
