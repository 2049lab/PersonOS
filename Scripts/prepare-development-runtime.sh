#!/bin/bash
# Keep dependencies beside the desktop. Only the standalone installer owns the
# scheduled worker's environment. A local build still uses the host Python stdlib.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source Scripts/retrieval-runtime.sh
contents="${1:?Pass an absolute app Contents directory}"
resources="$contents/Resources"
runtime="$resources/Runtime"
root="$runtime/Archive"
if [[ "$contents" != /*/Contents || -L "$contents" || -L "$resources" || -L "$runtime" || -L "$root" ]]; then
    echo "Expected a local app staging directory." >&2
    exit 2
fi
# A copied venv launcher needs the real installation directory, even when the
# developer invokes Python via a shim or a symlink on PATH.
base=$(python3.11 -IB -c 'import os, sys; print(os.path.realpath(sys._base_executable))')
if [[ -e "$root" ]]; then
    if [[ ! -f "$root/.personos-development" ]]; then
        echo "An unmanaged runtime is present. Use a fresh app staging directory." >&2
        exit 1
    fi
    if [[ "$(cat "$root/.personos-development")" == "$base" ]] &&
       cmp -s Mac/Kristal/requirements.txt "$root/requirements.txt" &&
       check_retrieval_packages "$root/bin/python3.11" 2>/dev/null; then
        exit 0
    fi
fi
mkdir -p "$runtime"
stage=$(mktemp -d "$runtime/.desktop.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
next="$stage/Archive"
"$base" -IB -m venv --copies --without-pip "$next"
# Only the versioned interpreter is used by the app. Drop duplicate executables
# and activation scripts that refer to the temporary build directory.
find "$next/bin" -mindepth 1 ! -name python3.11 -delete
install_archive_packages "$base" "$next/lib/python3.11/site-packages"
check_retrieval_runtime "$next/bin/python3.11"
printf '%s\n' "$base" > "$next/.personos-development"
cp Mac/Kristal/requirements.txt "$next/"
if [[ -d "$root" ]]; then mv "$root" "$stage/previous"; fi
if ! mv "$next" "$root"; then
    if [[ -d "$stage/previous" ]]; then mv "$stage/previous" "$root"; fi
    exit 1
fi
