#!/bin/bash
# Build the widget inside the staged macOS app and sign nested code inside out.
set -euo pipefail
umask 022
if [[ $# -ne 1 || "$1" != /*.app || ! -f "$1/Contents/Info.plist" ]]; then
    echo "Usage: /bin/bash Widgets/build.sh /absolute/path/PersonOS.app" >&2
    exit 2
fi
source_dir=$(cd "$(dirname "$0")" && pwd)
contents="$1/Contents"
host_info="$contents/Info.plist"
if [[ $(plutil -extract CFBundleIdentifier raw "$host_info") != com.personos.local ]]; then
    echo "Expected the com.personos.local app bundle." >&2
    exit 2
fi
workspace=$(mktemp -d "${TMPDIR:-/tmp}/PersonOSWidget.XXXXXXXX")
trap 'rm -rf "$workspace"' EXIT
extension="$workspace/PersonOSWidget.appex"
executable="$extension/Contents/MacOS/PersonOSWidget"
info="$extension/Contents/Info.plist"
mkdir -p "$extension/Contents/MacOS" "$extension/Contents/Resources" "$contents/PlugIns" "$contents/Resources"
# Use one vector catalog for both processes and the two iOS targets.
xcrun actool --platform macosx --target-device mac --minimum-deployment-target 14.0 \
    --compile "$extension/Contents/Resources" --output-format human-readable-text --warnings --errors \
    "$source_dir/Brand.xcassets"
cp "$extension/Contents/Resources/Assets.car" "$contents/Resources/"
cp "$source_dir/Info.plist" "$info"
python3 -IB "$source_dir/../Scripts/mac-localizations.py" --target widget --output "$extension/Contents/Resources"
for key in CFBundleVersion CFBundleShortVersionString; do
    if value=$(plutil -extract "$key" raw "$host_info" 2>/dev/null); then
        plutil -replace "$key" -string "$value" "$info"
    fi
done

# Mirror Xcode's app-extension LD_ENTRY_POINT. Swift's @main initializes the
# widget, but the extension host must run the XPC service around it.
xcrun --sdk macosx swiftc -swift-version 6 -O -parse-as-library \
    -target "$(uname -m)-apple-macosx14.0" -application-extension -D PERSONOS_WIDGET_EXTENSION \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -module-name PersonOSWidget -Xlinker -rpath -Xlinker @executable_path/../../../../Frameworks \
    "$source_dir/WidgetBridge.swift" "$source_dir/PersonOSWidget.swift" -o "$executable"
/bin/bash "$source_dir/verify-entry.sh" "$executable"

# A macOS team-prefixed group needs no portal registration. Derive its prefix from
# the actual signature, never a certificate's display name. "-" selects shortcuts only.
identity=${PERSONOS_SIGN_IDENTITY:-}
if [[ -z "$identity" ]]; then
    identity=$(security find-identity -v -p codesigning 2>/dev/null |
        awk '/"Apple Development:/ && !found {print $2; found=1}') || identity=""
fi
identity=${identity:--}
sign() {
    if ! /usr/bin/codesign --force --timestamp=none --sign "$identity" "$@" 2>"$workspace/sign.log"; then
        echo "Could not sign the PersonOS component. Check the local signing identity." >&2
        return 1
    fi
}

host_ent="$workspace/host.plist"
widget_ent="$workspace/widget.plist"
plutil -create xml1 "$host_ent"
plutil -create xml1 "$widget_ent"
plutil -insert 'com\.apple\.security\.app-sandbox' -bool true "$widget_ent"
if [[ "$identity" != "-" ]]; then
    sign "$extension"
    team=$(codesign -dvv "$extension" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $2}')
    if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
        echo "This identity has no macOS development team." >&2
        exit 1
    fi
    for ent in "$host_ent" "$widget_ent"; do
        plutil -insert 'com\.apple\.security\.application-groups' -array "$ent"
        plutil -insert 'com\.apple\.security\.application-groups.0' -string "$team.com.personos.local.widget" "$ent"
    done
else
    echo "Ad-hoc build. Widget shortcuts only, shared snapshots unavailable." >&2
fi

if [[ -n "${PERSONOS_ICLOUD_PROFILE:-}" ]]; then
    [[ "$identity" != "-" ]] || { echo "CloudKit requires a signing identity." >&2; exit 1; }
    security cms -D -i "$PERSONOS_ICLOUD_PROFILE" -o "$workspace/profile.plist"
    python3 "$source_dir/../Scripts/cloudkit-profile.py" "$workspace/profile.plist" "$host_ent" "$team" \
        "${PERSONOS_ICLOUD_ENVIRONMENT:-Development}"
    cp "$PERSONOS_ICLOUD_PROFILE" "$contents/embedded.provisionprofile"
elif [[ -e "$contents/embedded.provisionprofile" ]]; then
    mv "$contents/embedded.provisionprofile" "$workspace/previous.provisionprofile"
fi

helper="$contents/Helpers/PersonOSBridge"
if [[ -f "$helper" ]]; then sign "$helper"; fi
sign --entitlements "$widget_ent" "$extension"
destination="$contents/PlugIns/PersonOSWidget.appex"
if [[ -e "$destination" ]]; then mv "$destination" "$workspace/old.appex"; fi
mv "$extension" "$destination"
for helper in pico-node opencode agentsview-reader PersonOSVision; do
    if [[ -f "$contents/Helpers/$helper" ]]; then sign "$contents/Helpers/$helper"; fi
done
if [[ -f "$contents/Helpers/personos-node" ]]; then
    sign --identifier com.personos.node "$contents/Helpers/personos-node"
fi
sign --entitlements "$host_ent" "$1"
codesign --verify --strict --deep "$1"
