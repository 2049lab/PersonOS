#!/bin/bash
# Build the shared code once. Each scenario uses fresh homes and its own process.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source Scripts/hub-sources.sh
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
runtime=${1:-"$PWD/.build/Inbox/Resources/Runtime/Archive"}
[[ -x "$runtime/bin/python3.11" ]] || { echo "Pass an Archive runtime or build the inbox." >&2; exit 2; }
mkdir -p .build
tmp=$(mktemp -d "$PWD/.build/cross-device.XXXXXXXX")
trap '/usr/bin/find "$tmp" -depth -delete' EXIT
mkdir -p "$tmp/Resources/Runtime" "$tmp/Resources/Kristal"
ln -s "$(cd "$runtime" && pwd)" "$tmp/Resources/Runtime/Archive"
cp Mac/Kristal/archive.py "$tmp/Resources/Kristal/"
xcrun swiftc -swift-version 5 -parse-as-library Mac/Node/NodeLogin.swift Tests/NodeLoginCheck.swift -o "$tmp/login"
"$tmp/login"
sources=("${hub_sources[@]}" Mac/{Shared,Insights,Access,App}/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift)
for file in Mac/Node/*.swift Tests/{StudioLibraryCheck,NodeFolderCheck,NodeClipCheck}.swift; do
    case "$file" in
        */NodeMain.swift|Tests/*)
            sed 's/^@main //' "$file" > "$tmp/${file##*/}"
            sources+=("$tmp/${file##*/}");;
        *) sources+=("$file");;
    esac
done
xcrun swiftc -swift-version 5 -D PERSONOS_NODE -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0" \
    -j 4 -framework AVKit -framework Photos -framework PhotosUI -parse-as-library "${sources[@]}" Tests/CrossDeviceCheck.swift -o "$tmp/check"
for check in routes library folders clips; do
    root="$tmp/$check"
    mkdir -p "$root/home" "$root/tmp"
    HOME="$root/home" CFFIXED_USER_HOME="$root/home" TMPDIR="$root/tmp/" PERSONOS_HOME="$root/archive" \
        PERSONOS_MEDIA="$root/media" PERSONOS_TEST_CASE="$check" "$tmp/check"
done
