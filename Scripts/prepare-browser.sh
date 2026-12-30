#!/bin/bash
# Use the upstream browser builds. No remote code is loaded by the extension.
set -euo pipefail
# Specialize only the staging copy; never rewrite the development or daily extension.
if [[ "$#" -gt 0 ]]; then
    [[ "$1" == --separate && ( "$#" == 2 || "$#" == 3 ) ]] || exit 64
    python3 -IB - "$2" "${3:-}" <<'PYTHON'
import base64
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import uuid

app = Path(sys.argv[1]).absolute()
info_file = app / "Contents/Info.plist"
folder = app / "Contents/Resources/Browser"
manifest_file, native_file = folder / "manifest.json", folder / "native.mjs"
for file in (info_file, manifest_file, native_file):
    if file.resolve() != file or file.stat().st_nlink != 1:
        raise ValueError("Unexpected staging file")
info = plistlib.loads(info_file.read_bytes())
bundle = info["CFBundleIdentifier"]
identifier = uuid.UUID(bundle.rsplit(".", 1)[-1])
if bundle != "com.personos.library." + str(identifier):
    raise ValueError("Expected the independent application identifier")
host = "com.personos.library." + identifier.hex
manifest = json.loads(manifest_file.read_text())
native = native_file.read_text()
regular = "const host = 'com.personos.local';"
selected = "const host = '" + host + "';"
if native.count(regular) + native.count(selected) != 1:
    raise ValueError("Unknown browser bridge")
native = native.replace(regular, selected)

def extension_id(key):
    fingerprint = hashlib.sha256(base64.b64decode(key, validate=True)).hexdigest()[:32]
    return "".join(chr(ord("a") + int(ch, 16)) for ch in fingerprint)

previous = Path(sys.argv[2]).absolute() if sys.argv[2] else app
if previous != app or info.get("PersonOSBrowserExtensionID"):
    old = plistlib.loads((previous / "Contents/Info.plist").read_bytes())
    key = json.loads((previous / "Contents/Resources/Browser/manifest.json").read_text())["key"]
    if old["CFBundleIdentifier"] != bundle or old["PersonOSBrowserExtensionID"] != extension_id(key):
        raise ValueError("Previous extension belongs to another library")
else:
    # Chromium uses a public key for a stable unpacked ID. No private key is stored.
    ephemeral = subprocess.check_output(["/usr/bin/openssl", "genrsa", "2048"], stderr=subprocess.DEVNULL)
    public = subprocess.check_output(["/usr/bin/openssl", "rsa", "-pubout", "-outform", "DER"],
                                     input=ephemeral, stderr=subprocess.DEVNULL)
    key = base64.b64encode(public).decode("ascii")
if extension_id(key) == "fmiijgjgdlcnhfclofbhpmamhhjegbdn":
    raise ValueError("Independent extension required")
info["PersonOSBrowserExtensionID"] = extension_id(key)
manifest.update(key=key, name="PersonOS · 独立资料库 " + identifier.hex[:6])
manifest_file.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
native_file.write_text(native)
info_file.write_bytes(plistlib.dumps(info, sort_keys=False))
PYTHON
    exit 0
fi
cd "$(dirname "$0")/browser"
target=../../Browser/vendor
mkdir -p "$target"
if ! cmp -s package-lock.json node_modules/.personos-lock; then
    npm ci --no-audit --no-fund --ignore-scripts --prefer-offline
    cp package-lock.json node_modules/.personos-lock
fi
cp node_modules/defuddle/dist/index.full.js "$target/defuddle.js"
cp node_modules/markdown-it/dist/markdown-it.min.js "$target/markdown-it.js"
for license in node_modules/*/LICENSE*; do
    printf '\n%s\n\n' "$(basename "$(dirname "$license")")"
    cat "$license"
done > "$target/NOTICES.txt"
