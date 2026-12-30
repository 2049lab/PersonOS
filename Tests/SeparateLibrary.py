"""Exercise a separately compiled desktop without opening a window or a real store."""
from __future__ import annotations

import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid


def verify(app: Path) -> None:
    contents = app / "Contents"
    plist = plistlib.loads((contents / "Info.plist").read_bytes())
    prefix = "com.personos.library."
    identifier = plist["CFBundleIdentifier"]
    assert identifier == prefix + str(uuid.UUID(identifier.removeprefix(prefix)))
    assert not {"CFBundleURLTypes", "PersonOSBrowserStoreID"}.intersection(plist)
    for name in ("PlugIns", "Helpers/PersonOSBridge", "Helpers/personos-node", "Resources/AgentPlugins"):
        assert not (contents / name).exists()
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        fixture = root / "Fixture.app/Contents"
        binary = fixture / "MacOS/PersonOS"
        binary.parent.mkdir(parents=True)
        shutil.copy2(contents / "MacOS/PersonOS", binary)
        env = {"PATH": os.defpath, "PERSONOS_HOME": str(root / "other"), "PERSONOS_MEDIA": str(root / "media")}

        def launch(name: str, status: int) -> None:
            plist["CFBundleIdentifier"] = name
            info = fixture / "Info.plist"
            data = plistlib.dumps(plist)
            if not info.exists() or info.read_bytes() != data:
                info.write_bytes(data)
                subprocess.run(["codesign", "--force", "--sign", "-", fixture.parent], check=True)
            result = subprocess.run([binary, "--check-library"], env=env, capture_output=True, timeout=60)
            assert result.returncode == status, (name, result.returncode)
            assert not (root / "other").exists() and not (root / "media").exists()

        launch(prefix + "invalid", 78)
        libraries = Path.home() / "Library/Application Support/PersonOS Libraries"
        assert libraries.is_dir() and not libraries.is_symlink()
        key = str(uuid.uuid4())
        library = libraries / key
        library.mkdir(mode=0o700)
        try:
            launch(prefix + key, 0)
            assert (library / "Media").is_dir() and (library / ".kristal").is_dir()
            assert not (library / "PersonOS.sqlite3").exists()
            link = library / "PersonOS.sqlite3-wal"
            link.symlink_to(root / "missing")
            launch(prefix + key, 78)
            link.unlink()
            (library / "TiMem").symlink_to(root)
            launch(prefix + key, 78)
        finally:
            shutil.rmtree(library)


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
    print("Separate desktop checks passed")
