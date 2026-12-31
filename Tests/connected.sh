#!/bin/bash
# Standalone fixtures, including a loopback-only OAuth callback. No Hub checkout required.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .build
run=$(mktemp -d "$PWD/.build/connected.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
mkdir "$run/home" "$run/tmp" "$run/modules"
target="$(uname -m)-apple-macosx26.0"

run_connected_check() {
    local name=$1
    shift
    xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -target "$target" \
        -module-cache-path "$run/modules" "$@" "Tests/${name}Check.swift" -o "$run/$name"
    # Never forward the caller's tokens, proxy settings or credential paths.
    /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$run/home" CFFIXED_USER_HOME="$run/home" \
        TMPDIR="$run/tmp/" TZ=UTC "$run/$name"
}

python3 -IB Tests/test_google_desktop.py
shared=Mac/App/ConnectedSource.swift
run_connected_check ConnectedContacts "$shared" Mac/App/ConnectedContacts.swift
run_connected_check ConnectedMail "$shared" Mac/App/ConnectedMail{,Automation}.swift
run_connected_check ConnectedGitHub "$shared" Mac/App/ConnectedGitHub{,CLI}.swift
# The auth check uses an in-memory vault. The API check supplies its own auth actor.
run_connected_check ConnectedGoogleAuth "$shared" Mac/App/ConnectedGoogleAuth{,Callback}.swift
run_connected_check ConnectedGoogleAPI "$shared" Mac/App/ConnectedGoogleAPI{,Drive,Mail,Personal}.swift
run_connected_check PrivateItemLinks Mac/App/PrivateItemLinks.swift
