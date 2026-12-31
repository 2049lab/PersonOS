#!/bin/bash
# Exercise just the settings views. No real services, app delegate or credentials.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
run=$(mktemp -d "$PWD/.build/access-preferences.XXXXXXXX")
if [[ "${1:-}" == --keep ]]; then echo "$run"; else trap 'rm -rf "$run"' EXIT; fi
source Tests/mac-localization-probe.sh
mkdir -p "$PERSONOS_HOME" "$PERSONOS_MEDIA"

# Compile the shared styles and value types without starting the app or opening a library.
sed '/^struct DBRow /,$d' Mac/Shared/Library.swift > "$run/Library.swift"
sed '/^struct Mark:/,$d' Mac/App/Shell.swift > "$run/SharedUI.swift"
sed -n '/^struct Rule:/p' Mac/App/Shell.swift >> "$run/SharedUI.swift"
sed '/^struct PersonalHostSettings:/,$d' Mac/Access/PersonalHostSettings.swift > "$run/PersonalHostRow.swift"
sed '/^@MainActor final class AgentVault/,$d' Mac/Access/AgentTrust.swift > "$run/Identity.swift"

xcrun --sdk macosx swiftc -j 2 -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx26.0" \
    -module-cache-path .build/modules -whole-module-optimization -num-threads 2 \
    Mac/App/Design{Components,Tokens}.swift Mac/Access/{AccessSettings,AgentTrustSettings,RemoteSettings}.swift \
    Link/LinkedGrant.swift "$run"/{SharedUI,PersonalHostRow,Identity,Library}.swift \
    Tests/AccessPreferencesCheck.swift Tests/LocalizationProbe.swift -o "$binary"
python3 -IB Scripts/mac-localizations.py --output "$contents/Resources"
"$binary" en "$run" -AppleLanguages '(en-GB)'
"$binary" zh "$run" -AppleLanguages '(zh-Hans-CN,en-US)'
