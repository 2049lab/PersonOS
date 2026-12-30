#!/bin/bash
# Keep both entry points on the same protocol, parser and archive implementation.
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/hub-sources.sh
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
case "${1:-}" in
  "") dest="$PWD/.build/Node" ;;
  --inbox) dest="$PWD/.build/Inbox" ;;
  --embedded)
    [[ $# == 2 && "$2" == /*.app/Contents && -d "$2/Helpers" && -d "$2/Resources/Kristal" ]] || exit 2
    dest="$2/Helpers"
    ;;
  *) echo "Usage: Scripts/build-node.sh [--inbox | --embedded /path/PersonOS.app/Contents]" >&2; exit 2 ;;
esac
mkdir -p "$dest" .build/modules
if [[ "${1:-}" == --embedded ]]; then
  # Share the app's reviewed reader, browser, archive and runtime. No terminal in the app.
  cp Mac/Kristal/node_connections.py "$2/Resources/Kristal/"
  for resource in Helpers/agentsview-reader Resources/Browser/reader.html Resources/Kristal/{archive,story_sources}.py; do
    [[ -f "$2/$resource" ]] || { echo "Missing Node resource: $resource" >&2; exit 1; }
  done
  if [[ "${PERSONOS_DISTRIBUTION:-0}" == 1 ]]; then
    [[ -x "$2/Resources/Runtime/Archive/bin/python3.11" ]] || exit 1
  fi
elif [[ "${1:-}" == --inbox ]]; then
  stage=$(mktemp -d "$PWD/.build/node.XXXXXXXX")
  trap 'rm -rf "$stage"' EXIT
  mkdir "$stage/Resources"
  Scripts/prepare-runtime.sh "$stage"
  mkdir -p "$dest/Resources/Runtime" "$dest/Resources/Kristal"
  rsync -a --delete "$stage/Resources/Runtime/Archive/" "$dest/Resources/Runtime/Archive/"
  /bin/bash Scripts/prepare-library.sh "$dest/Resources/Kristal" "$dest/Resources/Runtime/Archive/bin/python3.11"
else
  python3 Hub/connectors/agent-sessions/build.py "$dest"
  mkdir -p "$dest/Resources/Kristal"
  cp Mac/Kristal/sync_defaults.json Mac/Kristal/{node_connections,story_sources}.py "$dest/Resources/Kristal/"
fi
if [[ "${1:-}" != --embedded ]]; then
  # Stage only the offline reader and its notices for the terminal.
  browser=$(mktemp -d "$PWD/.build/node-reader.XXXXXXXX")
  /bin/bash Hub/connectors/browser/prepare-browser.sh "$browser"
  reader="$dest/Resources/Browser"
  mkdir -p "$reader/vendor"
  cp "$browser"/reader.{html,css,js} "$reader/"
  cp "$browser"/vendor/{markdown-it.js,NOTICES.txt} "$reader/vendor/"
  rm -rf "$browser"
fi
sources=("${hub_sources[@]}" Mac/Shared/*.swift Mac/Insights/*.swift Mac/Access/*.swift Mac/App/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift Mac/Node/*.swift)
args=(-swift-version 5 -D PERSONOS_NODE -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0")
if [[ "${DEBUG:-0}" == 0 ]]; then args+=(-Osize -whole-module-optimization -num-threads 6 -Xlinker -dead_strip); fi
xcrun swiftc "${args[@]}" -j "${PERSONOS_SWIFT_JOBS:-6}" -framework AVKit -framework Photos -framework PhotosUI -parse-as-library \
  "${sources[@]}" -o "$dest/personos-node"
codesign --force --timestamp=none --identifier com.personos.node --sign "${PERSONOS_SIGN_IDENTITY:--}" "$dest/personos-node"
if [[ "${1:-}" != --embedded ]]; then Scripts/build-terminal.sh "$dest"; fi
echo "$dest"
