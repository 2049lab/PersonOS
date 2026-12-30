"""Stage or audit a signed PersonOS Sparkle feed. Never uploads, merges or notifies."""
from __future__ import annotations

import argparse
import base64
from dataclasses import dataclass
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import tomllib
import xml.etree.ElementTree as ET
import zipfile

SCRIPTS = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS))  # Also when run with python -I.
import release

FEEDS = "https://raw.githubusercontent.com/2049lab/PersonOS/main/updates"
BUNDLE = "com.personos.local"
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
PERSONOS = release.REPO + "/updates"
MAX_FEED = 64 * 1024
# bin/sign_update in Sparkle 2.11.2's official SwiftPM archive. Recheck on every upgrade.
SIGN_UPDATE_SHA256 = "43c249771bafc3aa581228abae00731a012d324691b8292860896635050be76b"
ET.register_namespace("sparkle", SPARKLE)
ET.register_namespace("personos", PERSONOS)
SU = "{" + SPARKLE + "}"
MARKER = "{" + PERSONOS + "}release"


def decoded(value: str, size: int) -> bytes:
    data = base64.b64decode(value, validate=True)
    if len(data) != size or base64.b64encode(data).decode() != value:
        raise ValueError(f"Expected canonical base64 for {size} bytes.")
    return data


def verify_signature(key: str, signature: str, content: bytes | Path) -> None:
    decoded(key, 32)
    decoded(signature, 64)
    path = content if isinstance(content, Path) else "-"
    result = subprocess.run(["/usr/bin/swift", SCRIPTS / "VerifyUpdate.swift", key, signature, path],
                            input=b"" if isinstance(content, Path) else content, timeout=180)
    if result.returncode:
        raise ValueError("EdDSA verification failed against PERSONOS_UPDATE_PUBLIC_KEY.")


class Signer:
    """Use only an explicitly chosen Sparkle account or a seed supplied on stdin."""

    def __init__(self, tool: Path, account: str | None, seed: bytes | None):
        if bool(account) == (seed is not None):
            raise ValueError("Choose exactly one signing identity.")
        if seed is not None:
            decoded(seed.decode("ascii"), 32)
        if hashlib.sha256(tool.read_bytes()).hexdigest() != SIGN_UPDATE_SHA256:
            raise ValueError("Expected the verified Sparkle 2.11.2 sign_update executable.")
        self.command = [tool, "--account", account] if account else [tool, "--ed-key-file", "-"]
        self.seed = seed

    def run(self, *args) -> str:
        return subprocess.check_output([*self.command, *args], input=self.seed or b"", timeout=180).decode().strip()

    def archive(self, image: Path) -> str:
        signature = self.run("-p", image)
        decoded(signature, 64)
        self.run("--verify", image, signature)
        return signature

    def xml(self, path: Path, body: bytes) -> bytes:
        path.write_bytes(body)
        self.run("--disable-signing-warning", "-p", path)
        self.run("--verify", path)
        return path.read_bytes()


@dataclass(frozen=True)
class Feed:
    tag: str
    build: int
    notes: str = ""
    minimum: str = ""
    length: int = 0
    signature: str = ""

    @property
    def paused(self) -> bool:
        return not self.signature

    @property
    def filename(self) -> str:
        return f"PersonOS-{self.tag[1:]}-arm64.dmg"

    def validate_version(self, channel: str) -> None:
        if (release.version_key(self.tag) <= release.version_key("v0.2.0-preview.4")
                or type(self.build) is not int or self.build <= 24):
            raise ValueError("Preview 4 and earlier builds have no embedded updater.")
        if channel != ("preview" if "-" in self.tag else "stable"):
            raise ValueError("Release tag and update channel disagree.")

    def render(self, channel: str) -> bytes:
        self.validate_version(channel)
        root = ET.Element("rss", version="2.0")
        rss = ET.SubElement(root, "channel")
        ET.SubElement(rss, "title").text = f"PersonOS {channel}"
        ET.SubElement(rss, SU + "bundleIdentifier").text = BUNDLE
        # Retain the high-water mark even when there is no downloadable item.
        ET.SubElement(rss, MARKER, tag=self.tag, build=str(self.build))
        if self.paused:
            ET.SubElement(rss, "description").text = "Updates paused"
        else:
            decoded(self.signature, 64)
            if (not self.notes.strip() or self.length < 1
                    or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", self.minimum)):
                raise ValueError("Missing release notes, archive length or minimum macOS version.")
            item = ET.SubElement(rss, "item")
            ET.SubElement(item, "title").text = f"PersonOS {self.tag}"
            if channel == "preview":
                ET.SubElement(item, SU + "channel").text = channel
            ET.SubElement(item, SU + "version").text = str(self.build)
            ET.SubElement(item, SU + "shortVersionString").text = self.tag[1:].split("-")[0]
            ET.SubElement(item, SU + "minimumSystemVersion").text = self.minimum
            ET.SubElement(item, "description", {SU + "format": "plain-text"}).text = self.notes
            ET.SubElement(item, "enclosure", {
                "url": f"{release.REPO}/releases/download/{self.tag}/{self.filename}",
                "type": "application/octet-stream", "length": str(self.length), SU + "edSignature": self.signature,
            })
        ET.indent(root, space="  ")
        return ET.tostring(root, encoding="utf-8", xml_declaration=True) + b"\n"


def read_feed(data: bytes, channel: str, key: str) -> Feed:
    if len(data) > MAX_FEED:
        raise ValueError("Oversized feed.")
    body, _, trailer = data.rpartition(b"<!-- sparkle-signatures:\n")
    match = re.fullmatch(rb"edSignature: ([A-Za-z0-9+/]{86}==)\nlength: ([0-9]+)\n-->\n", trailer)
    if not body or not match or str(len(body)).encode() != match[2]:
        raise ValueError("Missing or invalid Sparkle XML signature block.")
    verify_signature(key, match[1].decode(), body)
    root = ET.fromstring(body)
    marker = root.find("channel/" + MARKER)
    if marker is None:
        raise ValueError("Missing release marker.")
    tag, build = marker.attrib["tag"], int(marker.attrib["build"])
    item = root.find("channel/item")
    feed = Feed(tag, build)
    if item is not None:
        enclosure = item.find("enclosure")
        if enclosure is None:
            raise ValueError("Missing DMG enclosure.")
        feed = Feed(tag, build, item.findtext("description", ""), item.findtext(SU + "minimumSystemVersion", ""),
                    int(enclosure.attrib["length"]), enclosure.attrib[SU + "edSignature"])
    # Require the exact, single-channel schema. No extra items, URLs or directives.
    if body != feed.render(channel):
        raise ValueError("Unexpected feed content or channel.")
    return feed


def require_advance(previous: Feed | None, candidate: Feed) -> None:
    if previous and (candidate.build <= previous.build
                     or release.version_key(candidate.tag) <= release.version_key(previous.tag)):
        raise ValueError("Increase both the release version and build, including after a pause.")


def pause(previous: Feed | None) -> Feed:
    if previous is None or previous.paused:
        raise ValueError("Only a live, active channel can be paused.")
    return Feed(previous.tag, previous.build)


def inspect_app(contents: Path, info: dict, channel: str, key: str) -> str:
    expected = {
        "CFBundleIdentifier": BUNDLE, "PersonOSUpdateChannel": channel, "SUPublicEDKey": key,
        "SUFeedURL": f"{FEEDS}/{channel}.xml", "SURequireSignedFeed": True,
        "SURequireFeedBundleIdentifier": True, "SUVerifyUpdateBeforeExtraction": True,
        "SUEnableAutomaticChecks": True, "SUAutomaticallyUpdate": False, "SUShowReleaseNotes": True,
        "SUAllowsKeyRotationBeforeExtraction": False, "SUAllowsAutomaticUpdates": False,
    }
    for field, value in expected.items():
        if type(info.get(field)) is not type(value) or info[field] != value:
            raise ValueError(f"Unexpected {field} in the public DMG.")
    expiry = info.get("SUSignedFeedFailureExpirationInterval")
    if type(expiry) not in (int, float) or expiry != 0:
        raise ValueError("Unexpected SUSignedFeedFailureExpirationInterval in the public DMG.")
    framework = contents / "Frameworks/Sparkle.framework/Sparkle"
    if not framework.is_file() or not framework.resolve().is_relative_to(contents.resolve()):
        raise ValueError("Missing embedded Sparkle executable.")
    return info["LSMinimumSystemVersion"]


def download(url: str, dest: Path, limit: int, *, missing_ok: bool = False) -> bool:
    # No curlrc, credentials, HTTP redirects or inherited stdin.
    status = subprocess.check_output([
        "/usr/bin/curl", "-q", "--silent", "--show-error", "--location", "--proto", "=https",
        "--proto-redir", "=https", "--connect-timeout", "20", "--max-time", "900",
        "--max-filesize", str(limit), "--output", dest, "--write-out", "%{http_code}", url,
    ], stdin=subprocess.DEVNULL, timeout=920)
    if status == b"404" and missing_ok:
        return False
    if status != b"200" or not 0 < dest.stat().st_size <= limit:
        raise ValueError(f"Could not verify public download {url} (HTTP {status.decode()}).")
    return True


def git(*args: str) -> bytes:
    return subprocess.check_output(["git", *args], cwd=SCRIPTS.parent, stdin=subprocess.DEVNULL, timeout=15)


def baseline(folder: Path, channel: str, key: str, bootstrap: bool) -> Feed | None:
    path = f"updates/{channel}.xml"
    tracked = git("ls-tree", "refs/remotes/origin/main", "--", path)
    if not tracked and not bootstrap:
        raise ValueError("No feed on origin/main. Use --bootstrap only for the first release.")
    remote = folder / "current.xml"
    present = download(f"{FEEDS}/{channel}.xml", remote, MAX_FEED, missing_ok=bootstrap)
    if bootstrap:
        if tracked or present:
            raise ValueError("Cannot bootstrap an existing channel.")
        return None
    if not tracked or remote.read_bytes() != git("show", f"refs/remotes/origin/main:{path}"):
        raise ValueError("Refresh origin/main and wait for the public channel to match it.")
    return read_feed(remote.read_bytes(), channel, key)


def verified_image(folder: Path, spec: dict, channel: str, key: str) -> tuple[Path, str]:
    names, _, _ = release.render(spec, "{{downloads}}\n{{checksums}}")
    if spec.get("backport"):
        raise ValueError("Backports cannot replace the main update channel.")
    release.check_tag(spec)
    previous = plistlib.loads(git("show", f"refs/tags/{spec['previous']}:Mac/Info.plist"))
    if spec["mac"]["build"] <= int(previous["CFBundleVersion"]):
        raise ValueError("Build must advance beyond the comparison tag.")

    assets = folder / "assets"
    assets.mkdir()
    for name in names.values():
        for suffix, limit in (("", 8 * 1024**3), (".sha256", 1024)):
            url = f"{release.REPO}/releases/download/{spec['tag']}/{name}{suffix}"
            download(url, assets / (name + suffix), limit)
    minimum = None

    def inspect(contents: Path, info: dict) -> None:
        nonlocal minimum
        minimum = inspect_app(contents, info, channel, key)

    release.verify(assets, spec, names, inspect)
    if not minimum:
        raise ValueError("Missing verified app or minimum macOS version.")
    return assets / names["mac"], minimum


def audit_image(feed: Feed, image: Path, minimum: str, key: str) -> None:
    if (feed.minimum, feed.length, feed.filename) != (minimum, image.stat().st_size, image.name):
        raise ValueError("Feed differs from the verified GitHub release.")
    verify_signature(key, feed.signature, image)


def signing_tool(args: argparse.Namespace) -> Signer:
    tools = args.sparkle_bin
    if tools is None:
        tools = Path(subprocess.check_output(["/bin/bash", SCRIPTS / "sparkle.sh", "tools"],
                                             stdin=subprocess.DEVNULL, text=True, timeout=300).strip())
    return Signer(tools / "sign_update", args.account, args.seed)


def release_record(path: Path, channel: str) -> tuple[dict, Feed]:
    spec = tomllib.loads(path.read_text(encoding="utf-8"))
    version = Feed(spec["tag"], spec["mac"]["build"])
    version.validate_version(channel)
    return spec, version


def run(args: argparse.Namespace, folder: Path, channel: str, key: str) -> Feed:
    if args.command in ("check", "live"):
        data = args.feed.read_bytes()
        feed = read_feed(data, channel, key)
        if args.command == "live":
            if args.require_active and feed.paused:
                raise ValueError("This channel is paused. Do not send an update notification.")
            remote = folder / "live.xml"
            download(f"{FEEDS}/{channel}.xml", remote, MAX_FEED)
            if remote.read_bytes() != data:
                raise ValueError("The public feed does not match the reviewed bytes.")
        else:
            previous = baseline(folder, channel, key, args.bootstrap)
            if feed.paused:
                if feed != pause(previous):
                    raise ValueError("Pause must retain the last published tag and build.")
            else:
                require_advance(previous, feed)
        if not feed.paused:
            spec, version = release_record(args.record, channel)
            if (feed.tag, feed.build) != (version.tag, version.build):
                raise ValueError("The proposed feed does not match the release record.")
            image, minimum = verified_image(folder, spec, channel, key)
            audit_image(feed, image, minimum, key)
        return feed

    if args.output.exists() or args.output.is_symlink():
        raise ValueError("Choose a new output path for each signing attempt.")
    if args.command == "pause":
        feed = pause(baseline(folder, channel, key, False))
        signer = signing_tool(args)
    else:
        spec, version = release_record(args.record, channel)
        notes = args.notes.read_text(encoding="utf-8").strip()
        if not notes or len(notes.encode()) > MAX_FEED:
            raise ValueError("Supply concise, nonempty plain text release notes.")
        require_advance(baseline(folder, channel, key, args.bootstrap), version)
        image, minimum = verified_image(folder, spec, channel, key)
        signer = signing_tool(args)
        feed = Feed(version.tag, version.build, notes, minimum, image.stat().st_size, signer.archive(image))
        audit_image(feed, image, minimum, key)

    data = signer.xml(folder / "candidate.xml", feed.render(channel))
    if read_feed(data, channel, key) != feed:
        raise ValueError("Unexpected changes during feed signing.")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("xb") as stream:
        stream.write(data)
    return feed


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    for command, help_text in (
        ("stage", "Verify public assets and sign a candidate outside the live feed"),
        ("pause", "Sign a withdrawal for an existing active channel"),
        ("check", "Verify a proposed change against the public feed and origin/main"),
        ("live", "Verify the published feed against the reviewed file"),
    ):
        mode = sub.add_parser(command, help=help_text)
        if command == "live":
            mode.add_argument("--require-active", action="store_true", help="Fail on a paused feed before notifying")
        if command in ("stage", "check"):
            mode.add_argument("--bootstrap", action="store_true", help="Only for the first feed on this channel")
        if command != "pause":
            mode.add_argument("--record", type=Path, default=release.RELEASE / "current.toml")
        if command == "stage":
            mode.add_argument("--notes", required=True, type=Path, help="Reviewed UTF-8 plain text")
        if command in ("stage", "pause"):
            mode.add_argument("--sparkle-bin", type=Path, help="Pre-fetched Sparkle 2.11.2 SwiftPM bin directory")
            mode.add_argument("--output", required=True, type=Path, help="A new candidate XML file")
            identity = mode.add_mutually_exclusive_group(required=True)
            identity.add_argument("--account", help="Explicit Sparkle Keychain account")
            identity.add_argument("--key-stdin", action="store_true", help="Read base64 seed from a secure pipe")
        else:
            mode.add_argument("--feed", required=True, type=Path, help="Exact signed candidate XML")
    args = parser.parse_args()
    channel = os.environ.get("PERSONOS_UPDATE_CHANNEL")
    if channel not in ("stable", "preview"):
        parser.error("Set PERSONOS_UPDATE_CHANNEL to stable or preview.")
    key = os.environ.get("PERSONOS_UPDATE_PUBLIC_KEY", "")
    decoded(key, 32)
    if sys.platform != "darwin":
        parser.error("Use a Mac to check the public DMG and Sparkle signatures.")
    if args.command in ("stage", "pause"):
        if args.key_stdin and sys.stdin.isatty():
            parser.error("Pipe a seed from a secret manager. Never type it into the terminal.")
        # Drain the pipe before starting git or any release-assessment tools.
        args.seed = None
        if args.key_stdin:
            raw = sys.stdin.buffer.read(128)
            if len(raw) == 128:
                parser.error("Invalid signing seed length.")
            args.seed = raw.strip()
            decoded(args.seed.decode("ascii"), 32)
    with tempfile.TemporaryDirectory() as folder:
        feed = run(args, Path(folder), channel, key)
    print(args.command, channel, "paused" if feed.paused else "active", feed.tag, "build", feed.build)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, ET.ParseError, plistlib.InvalidFileException,
            subprocess.SubprocessError, zipfile.BadZipFile) as error:
        raise SystemExit(str(error)) from error
