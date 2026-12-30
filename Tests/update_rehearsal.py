"""Install a real signed Sparkle update between two disposable macOS fixture apps."""

from __future__ import annotations

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import urlsplit
import uuid
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Scripts"))
import appcast


def command(*args):
    return subprocess.check_output(args, timeout=180).decode().strip()


def prepare(directory: Path, origin: str, identifier: str) -> dict[str, bytes]:
    seed, public = subprocess.check_output(["/usr/bin/swift", "-e", """
        import Foundation
        import CryptoKit
        let key = Curve25519.Signing.PrivateKey()
        print(key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
    """], timeout=120).split()
    tools = Path(command("bash", "Scripts/sparkle.sh", "tools"))
    signer = appcast.Signer(tools / "sign_update", None, seed)
    os.environ.update(PERSONOS_STAGING_DIR=str(directory), PERSONOS_UPDATE_CHANNEL="preview",
                      PERSONOS_SIGN_IDENTITY="-", PERSONOS_UPDATE_PUBLIC_KEY=public.decode())
    target = directory / "PersonOS.app"
    info = target / "Contents/Info.plist"
    binary = target / "Contents/MacOS/Rehearsal"
    binary.parent.mkdir(parents=True)
    (target / "Contents/Resources").mkdir()
    info.write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=identifier, CFBundleName="Rehearsal", CFBundleExecutable="Rehearsal",
        CFBundlePackageType="APPL", CFBundleVersion="25", CFBundleShortVersionString="0.2.0",
        LSUIElement=True, NSAppTransportSecurity={"NSAllowsLocalNetworking": True},
    )))
    sdk = command("bash", "Scripts/sparkle.sh", "embed", target)
    config = plistlib.loads(info.read_bytes())
    config.update(SUFeedURL=origin + "/preview.xml", SUDefaultsDomain=identifier + ".updates", SUEnableAutomaticChecks=False)
    info.write_bytes(plistlib.dumps(config))
    command("xcrun", "clang", "-fobjc-arc", "-Werror", "-F", sdk, "-framework", "Sparkle",
            "-framework", "AppKit", "-Wl,-rpath,@executable_path/../Frameworks",
            "Tests/UpdateRehearsal.m", "-o", binary)
    command("bash", "Scripts/sparkle.sh", "sign", target)
    new = directory / "image" / target.name
    shutil.copytree(target, new, symlinks=True)
    (new / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(config, CFBundleVersion="26")))
    for bundle in (target, new):
        command("/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp=none", "-s", "-", bundle)
        command("/usr/bin/codesign", "--verify", "--deep", "--strict", bundle)
    dmg = directory / "update.dmg"
    command("/usr/bin/hdiutil", "create", "-fs", "HFS+", "-srcfolder", new.parent, "-volname", identifier[-12:],
            "-format", "UDZO", dmg)
    feed = appcast.Feed("v0.2.0-preview.6", 26, "Test only", "13.0", dmg.stat().st_size, signer.archive(dmg))
    rss = ET.fromstring(feed.render("preview"))
    rss.find("channel/" + appcast.SU + "bundleIdentifier").text = identifier
    rss.find("channel/item/enclosure").set("url", origin + "/update.dmg")
    signed = signer.xml(directory / "preview.xml", ET.tostring(rss, encoding="utf-8", xml_declaration=True))
    return {"/preview.xml": signed, "/update.dmg": dmg.read_bytes()}


def exercise(root: Path) -> None:
    identifier = "org.example.PersonOSRehearsal.r" + uuid.uuid4().hex
    (root / "owner").write_text(identifier)
    events = root / "events"
    events.touch()
    database = root / "canary.sqlite"
    with sqlite3.connect(database) as db:
        db.execute("CREATE TABLE pending(id TEXT PRIMARY KEY)")
        db.execute("INSERT INTO pending VALUES (?)", (identifier,))
    db.close()
    downloads = []

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            path = urlsplit(self.path).path
            if path not in assets:
                self.send_error(404)
                return
            downloads.append(path)
            self.send_response(200)
            self.send_header("Content-Type", "application/xml" if path.endswith(".xml") else "application/octet-stream")
            self.send_header("Content-Length", str(len(assets[path])))
            self.end_headers()
            self.wfile.write(assets[path])

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        assets = prepare(root, f"http://127.0.0.1:{server.server_port}", identifier)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            current = root / "PersonOS.app"
            result = subprocess.run([current / "Contents/MacOS/Rehearsal"], timeout=210)
            if result.returncode:
                raise RuntimeError(f"Test driver exited {result.returncode}: {events.read_text()}")
            end = time.monotonic() + 90
            while "launch 26" not in events.read_text() and time.monotonic() < end:
                time.sleep(0.2)
            timeline = events.read_text().splitlines()
            print(" -> ".join(timeline))
            if timeline != ["launch 25", "check", "defer", "check", "accept", "download", "extract", "install", "launch 26"]:
                raise RuntimeError("Unexpected Sparkle driver events")
            if downloads != ["/preview.xml", "/preview.xml", "/update.dmg"]:
                raise RuntimeError(f"Unexpected Sparkle requests: {downloads}")
            command("/usr/bin/codesign", "--verify", "--deep", "--strict", current)
            installed = plistlib.loads((current / "Contents/Info.plist").read_bytes())
            if installed["CFBundleVersion"] != "26" or installed["CFBundleIdentifier"] != identifier:
                raise RuntimeError("Unexpected build or app identity after replacement")
            with sqlite3.connect(database.as_uri() + "?mode=ro", uri=True) as db:
                if db.execute("SELECT * FROM pending").fetchall() != [(identifier,)]:
                    raise RuntimeError("Sibling database changed")
            db.close()
        finally:
            server.shutdown()
            thread.join(timeout=10)


if __name__ == "__main__":
    os.chdir(ROOT)
    (ROOT / ".build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="rehearsal-", dir=ROOT / ".build") as tmp:
        directory = Path(tmp)
        home = directory / "home"
        home.mkdir()
        os.environ.update(HOME=str(home), CFFIXED_USER_HOME=str(home), NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
        exercise(directory)
