#!/bin/bash
# Build a second local desktop from the matching development build, without
# registering plugins, a widget, a URL handler or a replacement background job.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ $# -ne 1 || "$1" != /*.app || -e "$1" || -L "$1" || ! -d "$(dirname "$1")" ]]; then
    echo 'Pass an unused absolute .app path in an existing directory.' >&2
    exit 2
fi
target="$1"
base="$PWD/.build/PersonOS.app"
if [[ ! -d "$base" || -L "$base" || -e "$base/Contents/Frameworks/Sparkle.framework" ]]; then
    echo 'Run Scripts/build.sh for this checkout first.' >&2
    exit 1
fi
codesign --verify --deep --strict "$base"
cmp "$base/Contents/Info.plist" Mac/Info.plist
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
source Scripts/hub-sources.sh
source Scripts/desktop.sh
tmp=$(mktemp -d "$(dirname "$target")/.personos-desktop.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
app="$tmp/$(basename "$target")"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Helpers"
ditto "$base/Contents/Resources" "$contents/Resources"
rm -rf "$contents/Resources/"{AgentPlugins,Connectors,Browser}
for helper in PersonOSVision agentsview-reader opencode pico-node; do
    if [[ -f "$base/Contents/Helpers/$helper" ]]; then
        ditto "$base/Contents/Helpers/$helper" "$contents/Helpers/$helper"
    fi
done
python3 -IB - "$app" <<'PY'
from pathlib import Path
import plistlib
import sys
import uuid

app = Path(sys.argv[1])
info = plistlib.loads(Path("Mac/Info.plist").read_bytes())
info["CFBundleIdentifier"] = f"com.personos.library.{uuid.uuid4()}"
info["CFBundleName"] = info["CFBundleDisplayName"] = app.stem
for key in ("CFBundleURLTypes", "PersonOSBrowserStoreID"):
    info.pop(key, None)
(app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
PY
args=(-swift-version 5 -j "${PERSONOS_SWIFT_JOBS:-2}" -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0")
if [[ "${DEBUG:-0}" == 0 ]]; then args+=(-O); fi
compile_desktop "$app" "${args[@]}" -D PERSONOS_SEPARATE_LIBRARY
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --deep "$app"
"$contents/MacOS/PersonOS" --check-library
mv -n "$app" "$target"
[[ ! -e "$app" ]]
echo "$target"
