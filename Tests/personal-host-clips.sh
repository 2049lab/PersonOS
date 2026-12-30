#!/bin/bash
# Exercise the actual browser worker and saved originals without an account,
# a running app, login items, Keychain, or a network connection.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
runtime=${1:-"$PWD/.build/Inbox/Resources/Runtime/Archive"}
[[ -x "$runtime/bin/python3.11" ]] || { echo 'Build the inbox or pass its Archive runtime directory.' >&2; exit 1; }
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/personal-host-clips.XXXXXXXX")
trap '/usr/bin/find "$stage" -depth -delete' EXIT
mkdir -p "$stage/Resources/Runtime" "$stage/Resources/Kristal" "$stage/home" "$stage/tmp"
ln -s "$(cd "$runtime" && pwd)" "$stage/Resources/Runtime/Archive"
cp Mac/Kristal/archive.py "$stage/Resources/Kristal/"
xcrun swiftc -swift-version 5 -D PERSONOS_NODE -parse-as-library \
    Mac/Shared/*.swift Link/ContextTags.swift Tests/PersonalHostClipCheck.swift -o "$stage/check"
export PERSONOS_HOME="$stage/library" PERSONOS_MEDIA="$stage/media"
export HOME="$stage/home" CFFIXED_USER_HOME="$stage/home" TMPDIR="$stage/tmp/"
"$stage/check"
