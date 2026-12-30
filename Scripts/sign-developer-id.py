#!/usr/bin/env python3
"""Sign a staged PersonOS distribution bundle. Inspect its layout offline with --dry-run."""
from __future__ import annotations

import argparse
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

CODESIGN = "/usr/bin/codesign"
WIDGET = Path("Contents/PlugIns/PersonOSWidget.appex")
SPARKLE = Path("Contents/Frameworks/Sparkle.framework")
SPARKLE_VERSION = SPARKLE / "Versions/B"
UPDATER = SPARKLE_VERSION / "Updater.app"
SPARKLE_LINKS = {
    SPARKLE / name: "Versions/Current/" + name
    for name in ("Sparkle", "Resources", "Autoupdate", "Updater.app")
}
SPARKLE_LINKS[SPARKLE / "Versions/Current"] = "B"
RUNTIME = Path("Contents/Resources/Runtime")
PYTHON = RUNTIME / "Archive"
HELPERS = ("PersonOSBridge", "PersonOSVision", "agentsview-reader", "pico-node", "opencode", "personos-node")
# Thin and universal Mach-O files, in both byte orders.
MAGIC = {bytes.fromhex(value) for value in (
    "feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca",
)}
# Only V8 and the JavaScriptCore runtime embedded in OpenCode need executable JIT pages.
ENTITLEMENTS = {
    "pico-node": ("com.apple.security.cs.allow-jit",),
    "opencode": ("com.apple.security.cs.allow-jit",),
    "PersonOSWidget.appex": ("com.apple.security.app-sandbox",),
    "PersonOS.app": ("com.apple.security.device.audio-input", "com.apple.security.automation.apple-events"),
}


def resolve_identity(identity: str) -> str:
    """Reject partial names, ambiguous certificates, development and installer identities."""
    listing = subprocess.check_output(
        ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True, timeout=30
    )
    matches = set()
    for line in listing.splitlines():
        match = re.fullmatch(
            r'\s*\d+\)\s+([0-9a-fA-F]{40})\s+"(Developer ID Application: .+ \([A-Z0-9]{10}\))"\s*', line
        )
        if match and (match[2] == identity or match[1].upper() == identity.upper()):
            matches.add(match[1].upper())
    if len(matches) != 1:
        raise ValueError("Specify one valid Developer ID Application identity by full name or SHA-1 fingerprint.")
    return matches.pop()


def check_bundle(bundle: Path, identifier: str, executable: str) -> None:
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    if not isinstance(info, dict) or (info.get("CFBundleIdentifier"), info.get("CFBundleExecutable")) != (
        identifier, executable
    ):
        raise ValueError(f"Unexpected identifier or executable in {bundle.name}")


def signing_order(app: Path) -> list[Path]:
    """Preflight every binary before changing anything. Bundle signing covers its main executable."""
    if app.name != "PersonOS.app" or app.is_symlink() or not app.is_dir():
        raise ValueError("Expected a staged PersonOS.app directory")
    executables = {Path("Contents/Helpers") / name for name in HELPERS}
    executables.add(PYTHON / "bin/python3.11")
    required = executables | {Path("Contents/MacOS/PersonOS"), WIDGET / "Contents/MacOS/PersonOSWidget"}
    updates = (app / SPARKLE).is_dir()
    links = SPARKLE_LINKS.copy() if updates else {}
    nested = [WIDGET]
    if updates:
        required.update({SPARKLE_VERSION / "Sparkle", SPARKLE_VERSION / "Autoupdate",
                         UPDATER / "Contents/MacOS/Updater"})
        nested = [SPARKLE_VERSION / "Autoupdate", UPDATER, SPARKLE, WIDGET]
    libraries = []
    for path in app.rglob("*"):
        relative = path.relative_to(app)
        if relative in links and path.is_symlink() and str(path.readlink()) == links[relative]:
            del links[relative]
            continue
        if path.is_symlink() or path.suffix == ".provisionprofile":
            raise ValueError(f"Unexpected link or provisioning profile: {relative}")
        if path.is_dir():
            if path.suffix in {".app", ".appex", ".framework", ".xpc"} and relative not in nested:
                raise ValueError(f"Unexpected nested bundle: {relative}")
            continue
        if not path.is_file():
            raise ValueError(f"Expected a regular file: {relative}")
        with path.open("rb") as stream:
            native = stream.read(4) in MAGIC
        if not native:
            if path.suffix in {".so", ".dylib", ".node"}:
                raise ValueError(f"Not a Mach-O library: {relative}")
            continue
        if path.stat().st_nlink != 1:
            raise ValueError(f"Refusing to sign hard-linked code: {relative}")
        if relative in required:
            required.remove(relative)
        elif path.suffix in {".so", ".dylib"} and relative.is_relative_to(PYTHON / "lib"):
            libraries.append(relative)
        else:
            raise ValueError(f"Unexpected Mach-O binary: {relative}")
    if required:
        raise ValueError(f"Missing Mach-O binary: {min(required)}")
    if links:
        raise ValueError(f"Missing framework link: {min(links)}")
    check_bundle(app, "com.personos.local", "PersonOS")
    check_bundle(app / WIDGET, "com.personos.local.widget", "PersonOSWidget")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if updates != bool(info.get("SUPublicEDKey")) or updates != bool(info.get("SUFeedURL")):
        raise ValueError("Sparkle framework and update configuration do not match")
    if updates:
        check_bundle(app / UPDATER, "org.sparkle-project.Sparkle.Updater", "Updater")
        framework = plistlib.loads((app / SPARKLE_VERSION / "Resources/Info.plist").read_bytes())
        if (framework.get("CFBundleIdentifier"), framework.get("CFBundleExecutable"),
                framework.get("CFBundleShortVersionString")) != ("org.sparkle-project.Sparkle", "Sparkle", "2.11.2"):
            raise ValueError("Unexpected Sparkle framework")
    # Libraries first, then the Python interpreter and native helpers, then bundles inside out.
    libraries.sort(key=lambda path: (path.suffix != ".dylib", path))
    return [app / path for path in libraries + sorted(executables) + nested] + [app]


def sign(targets: list[Path], fingerprint: str) -> None:
    # Apple's Developer ID CA and Developer ID Application leaf extensions.
    requirement = ("anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
                   "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists "
                   f'and certificate leaf = H"{fingerprint}"')
    with tempfile.TemporaryDirectory(prefix="personos-sign-") as directory:
        entitlements = Path(directory) / "entitlements.plist"
        for target in targets:
            args = [CODESIGN, "--force", "--options", "runtime", "--timestamp", "--sign", fingerprint]
            if target.name == "personos-node":
                args.extend(["--identifier", "com.personos.node"])
            if keys := ENTITLEMENTS.get(target.name):
                entitlements.write_bytes(plistlib.dumps(dict.fromkeys(keys, True)))
                args.extend(["--entitlements", str(entitlements)])
            subprocess.run([*args, target], check=True, timeout=180)
            # Python extension modules under Resources need their own verification.
            deep = ["--deep"] if target == targets[-1] else []
            subprocess.run([CODESIGN, "--verify", "--strict", "--all-architectures", *deep,
                            "-R=" + requirement, target], check=True, timeout=120)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, nargs="?", help="Staged PersonOS.app to sign in place")
    parser.add_argument("--identity", help="Full Developer ID Application name or SHA-1 fingerprint")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="Print the signing plan without accessing the keychain")
    mode.add_argument("--resolve-identity", action="store_true", help="Print the selected certificate fingerprint only")
    args = parser.parse_args()
    if args.resolve_identity:
        if args.app or not args.identity:
            parser.error("--resolve-identity expects --identity and no app.")
        print(resolve_identity(args.identity))
        return
    if not args.app:
        parser.error("Specify a staged PersonOS.app.")
    if args.dry_run and args.identity:
        parser.error("--dry-run inspects only the bundle. Omit --identity.")
    if not args.dry_run and not args.identity:
        parser.error("--identity is required for signing.")
    app = args.app.absolute()
    targets = signing_order(app)
    if args.dry_run:
        for target in targets:
            label = str(target.relative_to(app.parent))
            grant = " ".join(ENTITLEMENTS.get(target.name, ()))
            print(f"{label}  {grant}" if grant else label)
        print(f"{len(targets)} targets, hardened runtime and secure timestamps. No files modified.")
        return
    sign(targets, resolve_identity(args.identity))
    print(f"Signed and verified {len(targets)} Developer ID targets.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        sys.exit(f"Developer ID: {error}")
