#!/bin/bash
# Standalone Mac integration target. No installed runtime, app, vault or server.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source Scripts/hub-sources.sh
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .build/modules
run=$(mktemp -d "$PWD/.build/recovery.XXXXXXXX")
trap 'if [[ "$run" == "$PWD"/.build/recovery.???????? ]]; then /usr/bin/find "$run" -depth -delete; fi' EXIT
mkdir -p "$run/home" "$run/tmp" "$run/Resources/Kristal" "$run/Resources/Runtime/Archive/bin"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$(command -v python3)" > "$run/Resources/Runtime/Archive/bin/python3.11"
chmod +x "$run/Resources/Runtime/Archive/bin/python3.11"
# Simulate SDK read-back and a missing legacy attachment, without opening Kristal.
cat > "$run/Resources/Kristal/archive.py" <<'PY'
import json
import sys
from pathlib import Path

for line in sys.stdin:
    request = json.loads(line)
    assert request["op"] == "migrate"
    if request.get("path") and not Path(request["path"]).is_file():
        print(json.dumps(dict(error="fixture missing")), flush=True)
        continue
    capture = request["capture"]
    row = dict(capture=capture, channel=request["channel"], itemID=capture["id"], subtype="note", version=1)
    print(json.dumps(dict(rows=[row], revision="demo")), flush=True)
PY
sources=("${hub_sources[@]}" Mac/Shared/*.swift Mac/Insights/*.swift Mac/Access/*.swift Mac/App/*.swift
         Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift Mac/Node/NodeInstallation.swift Tests/RecoveryCheck.swift)
TMPDIR="$run/tmp/" xcrun swiftc -swift-version 5 -D PERSONOS_NODE -module-cache-path .build/modules -target "$(uname -m)-apple-macosx26.0" \
  -whole-module-optimization -Onone -num-threads 2 -framework AVKit -framework Photos -framework PhotosUI -parse-as-library "${sources[@]}" -o "$run/check"
export HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/" PERSONOS_MEDIA="$run/media"
for scenario in registry restore newer damage queue pairing; do
  PERSONOS_HOME="$run/$scenario" "$run/check" "$scenario"
done
