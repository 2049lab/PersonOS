#!/bin/bash
# Synthetic packages only. Never run or inspect a user's browser.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
run="$(mktemp -d)"
run="$(cd "$run" && pwd -P)"
trap 'python3 -IB -c "import shutil,sys;shutil.rmtree(sys.argv[1])" "$run"' EXIT
export HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/"
export PERSONOS_HOME="$run/unused" PERSONOS_MEDIA="$run/unused-media"
mkdir -p "$HOME" "$TMPDIR" "$run/modules"
app="$run/Independent.app"
mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources/Browser"
cp Browser/*.js Browser/*.mjs Browser/*.html Browser/*.css Browser/manifest.json "$app/Contents/Resources/Browser/"
cp -R Browser/vendor "$app/Contents/Resources/Browser/"
cp Mac/Info.plist "$app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleIdentifier -string "com.personos.library.$(uuidgen | tr '[:upper:]' '[:lower:]')" "$app/Contents/Info.plist"
bash Scripts/prepare-browser.sh --separate "$app"
first=$(/usr/bin/plutil -extract PersonOSBrowserExtensionID raw "$app/Contents/Info.plist")
bash Scripts/prepare-browser.sh --separate "$app"
test "$first" = "$(/usr/bin/plutil -extract PersonOSBrowserExtensionID raw "$app/Contents/Info.plist")"
swift=(xcrun swiftc -D PERSONOS_SEPARATE_LIBRARY -swift-version 5 -module-cache-path "$run/modules"
       -target "$(uname -m)-apple-macosx26.0" Mac/Shared/*.swift Link/ContextTags.swift)
helper="$app/Contents/Helpers/PersonOSBridge"
"${swift[@]}" Mac/Host/*.swift -o "$helper"
if "$helper" chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/ </dev/null; then exit 1; else test "$?" -eq 64; fi
"${swift[@]}" Mac/Host/BrowserRoute.swift Mac/App/BrowserExtension.swift Tests/BrowserIsolationCheck.swift -o "$run/check"
"$run/check" "$HOME" "$app"
test ! -e "$PERSONOS_HOME"
