#!/bin/bash
# Build with existing development assets only. Do not change the developer account or install on a device.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
/bin/bash ../Scripts/prepare-hub.sh
xcodegen generate
xcodebuild -quiet -project PersonOS.xcodeproj -scheme PersonOS -configuration Debug \
    -destination 'generic/platform=iOS' -derivedDataPath .build/RemoteDevice build
app=".build/RemoteDevice/Build/Products/Debug-iphoneos/PersonOS.app"
codesign --verify --deep --strict "$app"
environment=$(codesign -d --entitlements :- "$app" 2>/dev/null | plutil -extract aps-environment raw -)
expected=$(plutil -extract POAPNSEnvironment raw "$app/Info.plist")
if [[ "$environment" != development || "$environment" != "$expected" ]]; then
    echo "Expected an APNs development profile and matching client configuration." >&2
    exit 1
fi
version=$(plutil -extract CFBundleVersion raw "$app/Info.plist")
[[ "$version" =~ ^[0-9]+([.][0-9]+)*$ ]]
scratch=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
trap '/usr/bin/find "$scratch" -depth -delete' EXIT
mkdir -p "$scratch/Payload"
ditto "$app" "$scratch/Payload/PersonOS.app"
ditto -c -k --norsrc --keepParent "$scratch/Payload" "$scratch/bundle.ipa"
ditto -x -k "$scratch/bundle.ipa" "$scratch/check"
unpacked="$scratch/check/Payload/PersonOS.app"
codesign --verify --deep --strict "$unpacked"
test -f "$unpacked/embedded.mobileprovision"
test -f "$unpacked/PlugIns/PersonOSWidget.appex/embedded.mobileprovision"
output="$PWD/.build/PersonOS-iPhone-$version-Development.ipa"
mv -f "$scratch/bundle.ipa" "$output"
printf '%s\n' "$output"
