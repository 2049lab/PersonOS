#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -n "${PERSONOS_BROWSER_STORE_ID:-}" && ! "$PERSONOS_BROWSER_STORE_ID" =~ ^[a-p]{32}$ ]]; then
    echo "Invalid Chrome Web Store item ID." >&2
    exit 2
fi
source Scripts/hub-sources.sh
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]];then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
python3 Scripts/sync-design.py --check
mkdir -p .build/modules
app="$PWD/.build/PersonOS.app"
if [[ "${PERSONOS_DISTRIBUTION:-0}" == 1 ]]; then
  # A fresh path prevents signed remnants of old development builds from leaking into a DMG.
  app="${PERSONOS_STAGING_DIR:?Use Scripts/dmg.sh}/PersonOS.app"
  [[ ! -e "$app" ]] || exit 1
  export PERSONOS_SIGN_IDENTITY=-
  unset PERSONOS_ICLOUD_PROFILE PERSONOS_QPP_SOURCE PERSONOS_SAYVER_HOST
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
Scripts/prepare-pico.sh "$app/Contents"
Scripts/prepare-chat.sh "$app/Contents"
Scripts/prepare-kristal.sh "$app/Contents"
python3 Hub/connectors/agent-sessions/build.py "$app/Contents"
if [[ "$app" == "$PWD/.build/PersonOS.app" ]]; then
  # Incremental builds may still contain the separate v1 marketplaces.
  rm -rf "$app/Contents/Resources/AgentPlugins" "$app/Contents/Resources/Connectors"
fi
/bin/bash Hub/connectors/agent-access/package.sh "$app/Contents/Resources"
/bin/bash Hub/connectors/browser/prepare-browser.sh "$app/Contents/Resources/Browser"
cp Mac/Info.plist "$app/Contents/Info.plist"
cp Mac/Resources/PersonOS.icns "$app/Contents/Resources/"
cp Mac/Resources/Pico.png "$app/Contents/Resources/Pico.png"
ditto Hub/connectors/agent-sessions/icons "$app/Contents/Resources/AgentIcons"
ditto Mac/Resources/HardwareIcons "$app/Contents/Resources/HardwareIcons"
args=(-swift-version 5 -j 6 -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0")
if [[ "${DEBUG:-0}" == 0 ]]; then args+=(-O); fi
# Pin the same reviewed store identity in the app and the standalone helper.
bridge_args=("${args[@]}")
if [[ -n "${PERSONOS_BROWSER_STORE_ID:-}" ]]; then
    metadata=$(mktemp -d "$PWD/.build/browser-id.XXXXXXXX")
    trap 'unlink "$metadata/Info.plist"; rmdir "$metadata"' EXIT
    plutil -create xml1 "$metadata/Info.plist"
    for plist in "$metadata/Info.plist" "$app/Contents/Info.plist"; do
        plutil -insert PersonOSBrowserStoreID -string "$PERSONOS_BROWSER_STORE_ID" "$plist"
    done
    bridge_args+=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$metadata/Info.plist")
fi
xcrun swiftc "${bridge_args[@]}" Mac/Shared/*.swift Link/ContextTags.swift Mac/App/BrowserExtension.swift Mac/Host/*.swift -o "$app/Contents/Helpers/PersonOSBridge"
# SwiftUI.VideoPlayer needs the AVPlayerView superclass at runtime, even without direct AppKit references.
xcrun swiftc "${args[@]}" -framework AVKit -framework Photos -framework PhotosUI -parse-as-library Mac/Shared/*.swift Mac/App/*.swift "${hub_sources[@]}" Mac/Insights/*.swift Mac/Access/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift -o "$app/Contents/MacOS/PersonOS"
if [[ "${PERSONOS_DISTRIBUTION:-0}" == 1 ]]; then
  chmod -R a+rX "$app"
  xattr -cr "$app"
fi
/bin/bash Widgets/build.sh "$app"
echo "$app"
