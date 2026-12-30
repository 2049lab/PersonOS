#!/bin/bash
# Native, offline, no login items or delegates. No installation or signing step.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ -e Hub/.git ]] || { echo 'Requires the pinned Hub checkout.' >&2; exit 1; }
source Scripts/hub-sources.sh
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .build
run=$(mktemp -d "$PWD/.build/language-app.XXXXXXXX")
if [[ "${1:-}" != --keep ]]; then trap 'rm -rf "$run"' EXIT; fi
echo "$run"
source Tests/mac-localization-probe.sh
mkdir -p "$run/keys"
mkdir -p "$contents/Resources/CloudApps"
cp Hub/connectors/cloud-apps/resources/catalog.json "$contents/Resources/CloudApps/"
cp Mac/Resources/PersonOS.icns "$contents/Resources/"
cp -R Hub/connectors/agent-sessions/icons "$contents/Resources/AgentIcons"
sed 's/^@main //' Mac/App/Lifecycle.swift > "$run/Lifecycle.swift"
sources=()
for source in Mac/App/*.swift; do
    if [[ "$source" != Mac/App/Lifecycle.swift ]]; then sources+=("$source"); fi
done
xcrun --sdk macosx swiftc -j 2 -swift-version 5 -parse-as-library -emit-localized-strings -emit-localized-strings-path "$run/keys" -module-cache-path .build/modules \
    -target "$(uname -m)-apple-macosx26.0" -Onone -whole-module-optimization -num-threads 2 \
    -framework AVKit -framework Photos -framework PhotosUI \
    Mac/Shared/*.swift "${sources[@]}" "$run/Lifecycle.swift" "${hub_sources[@]}" Mac/Insights/*.swift \
    Mac/Access/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift \
    Tests/MacLocalizationAppCheck.swift Tests/LocalizationProbe.swift -o "$binary"
python3 -IB Scripts/mac-localizations.py --compiled "$run/keys" --output "$contents/Resources"
check_failure_exit
"$binary" en "$run" -AppleLanguages '(en-GB)'
"$binary" zh "$run" -AppleLanguages '(zh-Hans-CN,en-US)'
