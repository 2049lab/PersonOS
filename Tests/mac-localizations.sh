#!/bin/bash
# Offline. Only compile the resource probe and the production update channel and lock labels.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
run=$(mktemp -d "$PWD/.build/mac-localizations.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
export HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/"
contents="$run/LanguageCheck.app/Contents"
mkdir -p "$HOME" "$TMPDIR" "$contents/MacOS"
cp Mac/Info.plist "$contents/Info.plist"
plutil -replace CFBundleIdentifier -string org.example.PersonOSLanguageCheck "$contents/Info.plist"
python3 -IB Scripts/mac-localizations.py --audit --output "$contents/Resources"
binary="$contents/MacOS/PersonOS"
xcrun swiftc -j 2 -swift-version 5 -parse-as-library -module-cache-path .build/modules \
    Mac/App/AppUpdatePolicy.swift Mac/App/AutoLock.swift Tests/MacLocalizationCheck.swift -o "$binary"
"$binary" en -AppleLanguages '(en-GB)'
"$binary" zh -AppleLanguages '(zh-Hans-CN,en-US)'
"$binary" zh -AppleLanguages '(zh-TW,en-US)'
"$binary" zh -AppleLanguages '(fr,zh-CN,en)'
"$binary" en -AppleLanguages '(fr)'
