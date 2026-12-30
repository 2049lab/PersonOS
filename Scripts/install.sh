#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--app-only" ) ]]; then
  echo 'Usage: Scripts/install.sh [--app-only]' >&2
  exit 2
fi
source_app="$PWD/.build/PersonOS.app"
destination="$HOME/Applications/PersonOS.app"
support="$HOME/Library/Application Support/PersonOS"
mkdir -p "$HOME/Applications" "$support"
umask 077
codesign --verify --strict --deep "$source_app"
/bin/bash Widgets/verify-entry.sh "$source_app/Contents/PlugIns/PersonOSWidget.appex/Contents/MacOS/PersonOSWidget"
if [[ -e "$destination" ]] && [[ "$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" != "com.personos.local" ]]; then
  echo 'A different app already occupies the install location.' >&2; exit 1
fi
if ps -ax -o comm= | grep -Fx "$destination/Contents/MacOS/PersonOS" >/dev/null; then
  echo "Quit PersonOS to update." >&2; exit 1
fi
stage=$(mktemp -d "$HOME/Applications/.personos.XXXXXXXX")
ditto "$source_app" "$stage/PersonOS.app"
codesign --verify --deep --strict "$stage/PersonOS.app"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/previous.app";fi
if ! mv "$stage/PersonOS.app" "$destination"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination";fi
    exit 1
fi
if [[ -d "$stage/previous.app" ]];then mv "$stage/previous.app" "$PWD/.build/previous-$(date +%s).bundle";fi
rmdir "$stage"
if [[ "${1:-}" != "--app-only" ]]; then
  registration=$(mktemp -d "$PWD/.build/browser-registration.XXXXXXXX")
  trap 'rm -rf "$registration"' EXIT
  xcrun swiftc -parse-as-library Mac/App/BrowserExtension.swift Scripts/RegisterBrowser.swift -o "$registration/register"
  "$registration/register" "$destination" "$HOME/Library/Application Support"
  # Keep the original developer ID for users who already load this unpacked folder.
  ditto "$source_app/Contents/Resources/Browser" "$registration/Browser"
  key=$(plutil -extract key raw Hub/connectors/browser/manifest.json)
  plutil -replace key -string "$key" "$registration/Browser/manifest.json"
  plutil -convert json "$registration/Browser/manifest.json"
  ditto "$registration/Browser" "$support/Browser"
fi
# ditto preserves the original directory date, even when a new icon was packaged.
touch "$destination"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination"
pluginkit -a "$destination/Contents/PlugIns/PersonOSWidget.appex"
echo "$destination"
