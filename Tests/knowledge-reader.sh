#!/bin/bash
set -euo pipefail
umask 077
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
source_root="$(cd "${1:?Pass a course directory}" && pwd)"
cd "$(dirname "$0")/.."
mkdir -p .build
run=$(mktemp -d "$PWD/.build/reader-test.XXXXXXXX")
trap '/usr/bin/find "$run" -depth -delete' EXIT
if [[ ! -f "$source_root/course.json" ]]; then
    export PERSONOS_QPP_SOURCE="$source_root" # Legacy project layout.
fi
Scripts/prepare-kristal.sh "$run/Contents"
dir="$run/Contents/Resources/Kristal"
python="$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python"
"$python" -IB -c 'import json,sys; print(json.dumps(dict(action="import",path=sys.argv[1])))' "$source_root" |
    "$python" -IB "$dir/bridge.py" "$run/Store" > "$run/pages.json"
xcrun swiftc -parse-as-library -swift-version 5 -module-cache-path .build/modules Tests/KnowledgeReader.swift -o "$run/check"
"$run/check" "$dir" "$run/pages.json"
