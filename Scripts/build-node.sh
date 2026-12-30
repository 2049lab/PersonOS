#!/bin/bash
# Keep both entry points on the same protocol, parser and archive implementation.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
case "${1:-}" in
  "") dest="$PWD/.build/Node" ;;
  --inbox) dest="$PWD/.build/Inbox" ;;
  *) echo "Usage: Scripts/build-node.sh [--inbox]" >&2; exit 2 ;;
esac
mkdir -p "$dest" .build/modules
if [[ "${1:-}" == --inbox ]]; then
  stage=$(mktemp -d "$PWD/.build/node.XXXXXXXX")
  trap 'rm -rf "$stage"' EXIT
  mkdir "$stage/Resources"
  Scripts/prepare-runtime.sh "$stage"
  mkdir -p "$dest/Resources/Runtime" "$dest/Resources/Kristal"
  rsync -a --delete "$stage/Resources/Runtime/Archive/" "$dest/Resources/Runtime/Archive/"
  /bin/bash Scripts/prepare-library.sh "$dest/Resources/Kristal" "$dest/Resources/Runtime/Archive/bin/python3.11"
else
  python3 Scripts/prepare-agentsview.py "$dest"
  mkdir -p "$dest/Resources/Kristal"
  cp Mac/Kristal/{node_connections,story_sources}.py "$dest/Resources/Kristal/"
fi
# The standalone reader ships only the local Markdown renderer and its notices.
Scripts/prepare-browser.sh
reader="$dest/Resources/Browser"
mkdir -p "$reader/vendor"
cp Browser/reader.{html,css,js} "$reader/"
cp Browser/vendor/{markdown-it.js,NOTICES.txt} "$reader/vendor/"
sources=(Mac/Shared/*.swift Mac/Insights/*.swift Mac/Access/*.swift Mac/App/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift Mac/Node/*.swift)
args=(-swift-version 5 -D PERSONOS_NODE -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0")
if [[ "${DEBUG:-0}" == 0 ]]; then args+=(-Osize -whole-module-optimization -num-threads 6 -Xlinker -dead_strip); fi
xcrun swiftc "${args[@]}" -j 6 -framework AVKit -framework Photos -framework PhotosUI -parse-as-library \
  "${sources[@]}" -o "$dest/personos-node"
codesign --force --timestamp=none --identifier com.personos.node --sign "${PERSONOS_SIGN_IDENTITY:--}" "$dest/personos-node"
Scripts/build-terminal.sh "$dest"
echo "$dest"
