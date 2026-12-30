#!/bin/bash
# Use an isolated Kristal runtime and synthetic pixels. Never open an installed library.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p .build
root="$(mktemp -d "$PWD/.build/photo-link.XXXXXXXX")"
trap 'rm -rf "$root"' EXIT
export PERSONOS_HOME="$root/home"
mkdir -p "$root/Resources/Kristal"
cp Mac/Kristal/archive.py "$root/Resources/Kristal/"
if command -v uv >/dev/null 2>&1; then
    uv --no-config venv --python python3.11 "$root/Resources/Runtime/Archive"
    uv --no-config pip install --python "$root/Resources/Runtime/Archive/bin/python3.11" \
        --only-binary=:all: --index-url https://pypi.org/simple kristal==0.2.3
else
    python3.11 -I -m venv "$root/Resources/Runtime/Archive"
    "$root/Resources/Runtime/Archive/bin/python3.11" -IB -m pip --isolated install --disable-pip-version-check \
        --only-binary=:all: --index-url https://pypi.org/simple kristal==0.2.3
fi
xcrun swiftc -whole-module-optimization -swift-version 5 -parse-as-library Link/*.swift Mac/Shared/*.swift Mac/Access/{LinkListener,PhonePhotoInbox,PairedPhotos}.swift Tests/PhotoLinkCheck.swift -o "$root/fixture"
"$root/fixture"
