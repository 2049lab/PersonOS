#!/bin/bash
# Build an ad-hoc preview on a clean volume. No credentials or signing team required.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
bash AppleSync/Tests/run.sh
out="$PWD/.build/releases"
mkdir -p "$out"
work=$(mktemp -d "$out/stage.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export PERSONOS_STAGING_DIR="$work/volume" PERSONOS_DISTRIBUTION=1 DEBUG=0
mkdir "$PERSONOS_STAGING_DIR"
Scripts/build.sh
app="$PERSONOS_STAGING_DIR/PersonOS.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
name="PersonOS-$version-$build-macOS-$(uname -m).dmg"
codesign --verify --strict --deep "$app"
python3 -IB Tests/release.py "$app"
ln -s /Applications "$PERSONOS_STAGING_DIR/Applications"
cp docs/install-mac.txt "$PERSONOS_STAGING_DIR/安装说明.txt"
cp LICENSE "$PERSONOS_STAGING_DIR/LICENSE.txt"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "PersonOS $version" \
    -srcfolder "$PERSONOS_STAGING_DIR" "$work/$name"
hdiutil verify -quiet "$work/$name"
mv "$work/$name" "$out/$name"
(cd "$out" && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
echo "$out/$name"
