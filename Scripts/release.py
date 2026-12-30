"""Prepare or audit a GitHub release locally. No signing, uploads or tag changes."""
from __future__ import annotations

import argparse
import base64
from collections.abc import Callable
import hashlib
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
import zipfile

RELEASE = Path(__file__).resolve().parents[1] / "docs/releases"
REPO = "https://github.com/2049lab/PersonOS"
CORE = r"(?:0|[1-9][0-9]*)"
VERSION = rf"{CORE}\.{CORE}\.{CORE}"


def version_key(tag: str) -> tuple[int, ...]:
    match = re.fullmatch(rf"v({VERSION})(?:-(beta|preview|rc)\.([1-9][0-9]*))?", tag)
    if not match:
        raise ValueError(f"Invalid tag {tag}")
    version, channel, number = match.groups()
    # Renaming preview to beta on the same core version would lower SemVer precedence.
    if (channel == "preview" and version != "0.2.0") or (version == "0.2.0" and channel == "beta"):
        raise ValueError("Keep preview on the 0.2.0 line. Use beta on new lines.")
    rank = {"beta": 0, "preview": 1, "rc": 2, None: 3}
    return (*map(int, version.split(".")), rank[channel], int(number or 0))


def render(spec: dict, template: str) -> tuple[dict, str, dict]:
    tag, previous, mac = spec["tag"], spec["previous"], spec["mac"]
    if version_key(tag) <= version_key(previous):
        raise ValueError("The release must be newer than its comparison tag.")
    if not re.fullmatch("[0-9a-f]{40}", spec["revision"]):
        raise ValueError("Record the full source commit.")
    version = tag[1:]
    prerelease = "-" in version
    base = f"{REPO}/releases/download/{tag}/"
    if mac["arch"] != "arm64" or type(mac["build"]) is not int or mac["build"] < 1:
        raise ValueError("Expected an Apple silicon build with a positive build number.")
    names = {"mac": f"PersonOS-{version}-{mac['arch']}.dmg"}
    fields = {
        "compare_url": f"{REPO}/compare/{previous}...{tag}", "version": version,
        "version_zh": version.replace("0.2.0-preview.", "预览版 "), "build": str(mac["build"]),
        "mac_url": base + names["mac"], "revision_url": f"{REPO}/commit/{spec['revision']}",
        "bundled_chrome": mac["bundled_chrome"],
    }
    rows = [
        "| Component | Version | Requirements | Download | SHA-256 |",
        "| --- | --- | --- | --- | --- |",
        f"| PersonOS for Mac | {version} · Build {mac['build']} | {mac['requirements']} "
        f"| [Mac installer]({fields['mac_url']}) | [DMG checksum]({fields['mac_url']}.sha256) |",
    ]
    if "chrome" in spec:
        chrome = spec["chrome"]
        ext = chrome["version"]
        if not re.fullmatch(VERSION, ext) or not 0 < max(map(int, ext.split("."))) <= 65535:
            raise ValueError("Expected a three-part numeric Chrome version.")
        if not re.fullmatch("[a-p]{32}", chrome["id"]) or type(chrome["minimum"]) is not int or chrome["minimum"] < 1:
            raise ValueError("Invalid Chrome ID or minimum version.")
        names["chrome"] = f"PersonOS-Chrome-Extension-{ext}.zip"
        url = base + names["chrome"]
        fields.update(chrome_url=url, chrome_version=ext, chrome_minimum=str(chrome["minimum"]))
        rows.append(f"| PersonOS Chrome Extension | {ext} | Chrome {chrome['minimum']}+ · Mac app above "
                    f"| [Chrome extension ZIP]({url}) | [ZIP checksum]({url}.sha256) |")
    for component in names:
        if not re.fullmatch("[0-9a-f]{64}", spec[component]["sha256"]):
            raise ValueError(f"Invalid SHA-256 for {component}")
    commands = [f"shasum -a 256 -c {name}.sha256" for name in names.values()]
    fields.update(downloads="\n".join(rows), checksums="\n".join(["```sh", *commands, "```"]))
    for field in ("{{downloads}}", "{{checksums}}"):
        if template.count(field) != 1:
            raise ValueError(f"Expected exactly one {field} in the release notes.")
    notes = template
    for name, value in fields.items():
        notes = notes.replace("{{" + name + "}}", value)
    if "{{" in notes or "}}" in notes or "/releases/download/" in template:
        raise ValueError("Unresolved field or hard-coded asset URL in notes.")
    payload = dict(tag_name=tag, name="PersonOS " + tag, draft=True, prerelease=prerelease,
                   target_commitish=spec["revision"], body=notes,
                   make_latest="false" if prerelease or spec.get("backport") else "true")
    return names, notes, payload


def check_chrome(path: Path, chrome: dict) -> None:
    with zipfile.ZipFile(path) as archive:
        files = archive.namelist()
        if len(files) != len(set(files)) or "manifest.json" not in files or archive.testzip():
            raise ValueError("Expected an intact extension ZIP with a single root manifest.")
        manifest = json.loads(archive.read("manifest.json"))
    if not manifest.get("key"):
        raise ValueError("Use the manual-install ZIP with its public key. Keep the store upload private.")
    digest = hashlib.sha256(base64.b64decode(manifest["key"], validate=True)).hexdigest()
    identity = digest[:32].translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop"))
    if (identity != chrome["id"] or manifest.get("manifest_version") != 3
            or manifest.get("version") != chrome["version"]
            or manifest.get("minimum_chrome_version") != str(chrome["minimum"])):
        raise ValueError("Chrome ID, manifest version or minimum Chrome version differs from the record.")


def check_build(info: dict, spec: dict) -> None:
    core = spec["tag"][1:].split("-")[0]
    if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (core, str(spec["mac"]["build"])):
        raise ValueError("The Mac version or build differs from the release record.")


def check_provenance(info: dict, spec: dict) -> None:
    if spec["mac"]["build"] <= 24:
        return
    revision = spec["revision"]
    if info.get("PersonOSSourceRevision") != revision:
        raise ValueError("The packaged source revision differs from the release record.")
    hub = subprocess.check_output(["git", "rev-parse", "--verify", revision + ":Hub"],
                                  cwd=RELEASE, timeout=15).decode().strip()
    if info.get("PersonOSHubRevision") != hub:
        raise ValueError("The packaged Hub differs from the pinned revision.")


def check_tag(spec: dict) -> None:
    def git(*args: str) -> bytes:
        return subprocess.check_output(["git", *args], cwd=RELEASE, timeout=15)

    tag = "refs/tags/" + spec["tag"]
    if git("rev-parse", "--verify", tag + "^{commit}").decode().strip() != spec["revision"]:
        raise ValueError("The local tag differs from the release record.")
    check_build(plistlib.loads(git("show", spec["revision"] + ":Mac/Info.plist")), spec)


def check_mac(image: Path, spec: dict, inspect_app: Callable[[Path, dict], None] | None = None) -> None:
    def run(*args: str | Path) -> None:
        subprocess.run(args, check=True, timeout=120)

    run("xcrun", "stapler", "validate", image)
    run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", image)
    with tempfile.TemporaryDirectory() as mount:
        run("hdiutil", "attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", mount, image)
        try:
            app = Path(mount) / "PersonOS.app"
            contents = app / "Contents"
            run("codesign", "--verify", "--deep", "--strict", app)
            run("spctl", "--assess", "--type", "execute", app)
            run("lipo", contents / "MacOS/PersonOS", "-verify_arch", spec["mac"]["arch"])
            info = plistlib.loads((contents / "Info.plist").read_bytes())
            check_build(info, spec)
            check_provenance(info, spec)
            bundled = json.loads((contents / "Resources/Browser/manifest.json").read_bytes())
            if bundled["version"] != spec["mac"]["bundled_chrome"]:
                raise ValueError("Unexpected bundled browser version.")
            if "chrome" in spec and info.get("PersonOSBrowserStoreID") != spec["chrome"]["id"]:
                raise ValueError("The Mac app and manual extension use different Chrome IDs.")
            if inspect_app is not None:
                inspect_app(contents, info)
        finally:
            run("hdiutil", "detach", "-quiet", mount)


def verify(assets: Path, spec: dict, names: dict, inspect_app: Callable[[Path, dict], None] | None = None) -> None:
    expected = {n + suffix for n in names.values() for suffix in ("", ".sha256")}
    if {p.name for p in assets.iterdir()} != expected:
        raise ValueError("Unexpected or missing assets. Keep only the public files and checksums here.")
    for component, name in names.items():
        file = assets / name
        checksum = assets / (name + ".sha256")
        if any(p.is_symlink() or not p.is_file() for p in (file, checksum)):
            raise ValueError("Release assets must be regular files.")
        with file.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        if digest != spec[component]["sha256"] or checksum.read_bytes() != f"{digest}  {name}\n".encode():
            raise ValueError(f"Unexpected bytes or checksum filename for {name}")
        if component == "chrome":
            check_chrome(file, spec[component])
    if sys.platform == "darwin":
        check_mac((assets / names["mac"]).resolve(), spec, inspect_app)
    elif inspect_app is not None:
        raise ValueError("Inspecting a distributed app requires macOS.")


def stage(out: Path, spec: dict, sources: dict, names: dict, notes: str, payload: dict) -> None:
    if out.exists() or out.is_symlink():
        raise FileExistsError(f"Choose a new directory. {out} already exists.")
    if sources.keys() != names.keys():
        raise ValueError("Supply exactly the components declared in current.toml.")
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as folder:
        root = Path(folder) / "release"
        assets = root / "assets"
        assets.mkdir(parents=True)
        for key, name in names.items():
            shutil.copyfile(sources[key], assets / name)
            (assets / (name + ".sha256")).write_bytes(f"{spec[key]['sha256']}  {name}\n".encode())
        verify(assets, spec, names)
        (root / "notes.md").write_text(notes)
        (root / "draft.json").write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n")
        root.rename(out)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--stage", type=Path, help="Create an unused directory for the release draft")
    mode.add_argument("--verify", type=Path, help="Check a directory of downloaded public assets")
    parser.add_argument("--dmg", type=Path, help="Verified, stapled Mac disk image")
    parser.add_argument("--chrome", type=Path, help="Tested manual-install ZIP")
    args = parser.parse_args()
    spec = tomllib.loads((RELEASE / "current.toml").read_text())
    names, notes, payload = render(spec, (RELEASE / "notes.md").read_text())
    if args.stage:
        check_tag(spec)
        sources = {k: v for k, v in {"mac": args.dmg, "chrome": args.chrome}.items() if v}
        stage(args.stage, spec, sources, names, notes, payload)
    elif args.dmg or args.chrome:
        parser.error("--dmg and --chrome require --stage")
    elif args.verify:
        verify(args.verify, spec, names)
    else:
        print(notes, end="")
        return
    print("Verified", payload["name"], *names.values(), sep="\n")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
