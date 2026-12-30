"""Stage the reviewed, public unpacked extension before signing the Mac app."""
from __future__ import annotations

import base64
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
# Pin the extension independently of the next Mac release record. Never use a moving URL.
VERSION = "0.5.3"
NAME = f"PersonOS-Chrome-Extension-{VERSION}.zip"
URL = f"https://github.com/2049lab/PersonOS/releases/download/v0.2.0-preview.4/{NAME}"
SHA256 = "ddf4377010818b2052897cedc86d2f15b13d1c8ea3c483ebce41cda96485f696"


def verified(path: Path) -> bytes:
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != SHA256:
        raise ValueError(f"Unexpected browser ZIP. Check {path} against the published {NAME} checksum.")
    return data


def preview() -> bytes:
    if local := os.environ.get("PERSONOS_BROWSER_ZIP"):
        return verified(Path(local))
    cache = ROOT / ".build" / NAME
    if cache.is_file():
        return verified(cache)
    cache.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache.parent) as directory:
        download = Path(directory) / NAME
        subprocess.run(["curl", "--disable", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                        "--retry", "2", "--max-time", "60", "-o", str(download), URL], check=True)
        data = verified(download)
        download.replace(cache)
        return data


def stage(contents: Path) -> None:
    resources = contents / "Resources"
    browser = resources / "Browser"
    index = resources / "Kristal/hub-index.json"
    if (contents.name != "Contents" or contents.is_symlink() or resources.is_symlink()
            or browser.is_symlink() or index.parent.is_symlink() or index.is_symlink()):
        raise ValueError("Expected a staged app with regular browser resources.")
    info = plistlib.loads((ROOT / "Mac/Info.plist").read_bytes())
    if os.environ.get("PERSONOS_BROWSER_STORE_ID") not in (None, "", info["PersonOSBrowserStoreID"]):
        raise ValueError("The store ID must match the reviewed extension.")
    catalog = json.loads(index.read_bytes())
    entry, = [row for row in catalog["connectors"] + catalog.get("scoped", []) if row["id"] == "browser"]
    if entry["version"] not in ("0.5.1", VERSION):
        raise ValueError("Review the new Hub browser version before bundling.")
    entry["version"] = VERSION
    catalog["disclosures"]["browser"].update(
        reads="手动剪藏的网页、选文、截图和对话。可单独开启自动保存对话和新增书签。",
        saves="网页内容、原文链接、批注、标签、对话及新增书签的标题和网址",
    )
    # Only extract the exact verified bytes. A fresh directory also removes retired visit scripts.
    with tempfile.TemporaryDirectory(dir=resources) as directory:
        staged = Path(directory) / "Browser"
        with zipfile.ZipFile(io.BytesIO(preview())) as archive:
            manifest = json.loads(archive.read("manifest.json"))
            digest = hashlib.sha256(base64.b64decode(manifest["key"], validate=True)).hexdigest()
            identity = digest[:32].translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop"))
            if (identity != info["PersonOSBrowserStoreID"] or manifest["version"] != VERSION
                    or manifest["optional_permissions"] != ["bookmarks"]):
                raise ValueError("The reviewed extension and app must agree on the ID, version and permissions.")
            archive.extractall(staged)
        if browser.exists():
            shutil.rmtree(browser)
        staged.rename(browser)
    index.write_text(json.dumps(catalog, ensure_ascii=False, sort_keys=True, indent=2) + "\n")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 -IB Scripts/prepare-browser.py <app Contents directory>")
    stage(Path(sys.argv[1]))
