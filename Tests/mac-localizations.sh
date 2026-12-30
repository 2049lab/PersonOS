#!/bin/bash
# Offline. Only compile the resource probe and the production update channel and lock labels.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
run=$(mktemp -d "$PWD/.build/mac-localizations.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
source Tests/mac-localization-probe.sh
python3 -IB Scripts/mac-localizations.py --audit --output "$contents/Resources"
xcrun swiftc -j 2 -swift-version 5 -parse-as-library -module-cache-path .build/modules \
    Mac/App/AppUpdatePolicy.swift Mac/App/AutoLock.swift Tests/MacLocalizationCheck.swift Tests/LocalizationProbe.swift -o "$binary"
check_failure_exit
"$binary" en -AppleLanguages '(en-GB)'
"$binary" zh -AppleLanguages '(zh-Hans-CN,en-US)'
"$binary" zh -AppleLanguages '(zh-TW,en-US)'
"$binary" zh -AppleLanguages '(fr,zh-CN,en)'
"$binary" en -AppleLanguages '(fr)'
