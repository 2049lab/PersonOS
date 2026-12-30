#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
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
  unset PERSONOS_ICLOUD_PROFILE PERSONOS_COURSE_MODELS PERSONOS_QPP_SOURCE PERSONOS_SAYVER_HOST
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
python3 -IB Scripts/prepare-browser.py "$app/Contents"
cp Mac/Info.plist "$app/Contents/Info.plist"
python3 -IB Scripts/mac-localizations.py --output "$app/Contents/Resources"
cp Mac/Resources/PersonOS.icns "$app/Contents/Resources/"
cp Mac/Resources/Pico.png "$app/Contents/Resources/Pico.png"
ditto Hub/connectors/agent-sessions/icons "$app/Contents/Resources/AgentIcons"
ditto Mac/Resources/HardwareIcons "$app/Contents/Resources/HardwareIcons"
args=(-swift-version 5 -j "${PERSONOS_SWIFT_JOBS:-6}" -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0")
if [[ "${DEBUG:-0}" == 0 ]]; then args+=(-O); fi
xcrun swiftc "${args[@]}" Mac/Shared/*.swift Link/ContextTags.swift Mac/App/BrowserExtension.swift Mac/Host/*.swift -o "$app/Contents/Helpers/PersonOSBridge"
Scripts/build-node.sh --embedded "$app/Contents" >/dev/null
sparkle=$(bash Scripts/sparkle.sh embed "$app")
if [[ -n "$sparkle" ]]; then
  args+=(-D PERSONOS_SPARKLE -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
# SwiftUI.VideoPlayer needs the AVPlayerView superclass at runtime, even without direct AppKit references.
xcrun swiftc "${args[@]}" -framework AVKit -framework Photos -framework PhotosUI -parse-as-library Mac/Shared/*.swift Mac/App/*.swift "${hub_sources[@]}" Mac/Insights/*.swift Mac/Access/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift -o "$app/Contents/MacOS/PersonOS"
if [[ -n "$sparkle" ]]; then bash Scripts/sparkle.sh sign "$app"; fi
if [[ "${PERSONOS_DISTRIBUTION:-0}" == 1 ]]; then
  chmod -R a+rX "$app"
  xattr -cr "$app"
fi
/bin/bash Widgets/build.sh "$app"
echo "$app"
