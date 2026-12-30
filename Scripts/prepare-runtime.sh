#!/bin/bash
# Release builds use a dedicated, relocatable CPython. Never copy a developer venv or HOME.
set -euo pipefail
umask 022
cd "$(dirname "$0")/.."
target="${1:?Pass the app Contents directory}/Resources/Runtime"
source Scripts/retrieval-runtime.sh
check_retrieval_wheels
cache="$PWD/.build/ReleasePython"
uv python install --no-bin --install-dir "$cache" 3.11.15
case "$(uname -m)" in
    arm64) arch=aarch64 ;;
    x86_64) arch=x86_64 ;;
    *) exit 1 ;;
esac
base="$cache/cpython-3.11.15-macos-$arch-none"
python="$base/bin/python3.11"
stdlib="lib/python3.11"
mkdir "$target"
root="$target/Archive"
mkdir -p "$root/bin" "$root/$stdlib/site-packages"
install -m 755 "$python" "$root/bin/"
# Exclude installer metadata, tests, Tk, bytecode and the host's site packages.
rsync -a --exclude=__pycache__ --exclude='*.pyc' --exclude='*.pyo' --exclude=site-packages \
    --exclude=ensurepip --exclude='config-3.11-*' --exclude=tkinter --exclude='_tkinter.*' \
    --exclude=idlelib --exclude=turtledemo --exclude=test --exclude=tests \
    "$base/$stdlib/" "$root/$stdlib/"
"$python" -IB Scripts/relocate-python.py "$root/$stdlib/_sysconfigdata__darwin_darwin.py"
packages="$root/$stdlib/site-packages"
"$python" -IB -m pip --isolated install --disable-pip-version-check --index-url https://pypi.org/simple \
    --no-compile --only-binary=:all: --target "$packages" -r Mac/Kristal/requirements.txt \
    ${KRISTAL_WHEEL:+"$KRISTAL_WHEEL"} ${TIMEM_WHEEL:+"$TIMEM_WHEEL"}
# Console entry points and pip's wheel provenance embed absolute build paths.
rm -rf "$packages/bin"
find "$packages" -name direct_url.json -delete
# Compile only runtime imports. Stable co_filename paths keep build-machine details private.
"$python" -IB -m compileall -q --invalidation-mode unchecked-hash -s "$root" -p /PersonOS "$root/$stdlib"
while IFS= read -r -d '' binary; do
    codesign --force --timestamp=none --sign - "$binary"
done < <(find "$root" -type f \( -name python3.11 -o -name '*.so' -o -name '*.dylib' \) -print0)
check_retrieval_runtime "$root/bin/python3.11"
