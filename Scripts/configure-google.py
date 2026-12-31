"""Set release-specific Google desktop OAuth values before signing the Mac app."""
import json
import os
from pathlib import Path
import plistlib
import re
import sys


def configure(info, path):
    info.pop("PersonOSGoogleClientID", None)
    info.pop("PersonOSGoogleClientSecret", None)
    if not path:
        return
    try:
        app = json.loads(Path(path).read_bytes())["installed"]
        client = app["client_id"]
        secret = app.get("client_secret", "")
        if not re.fullmatch(r"[0-9]+(?:-[a-zA-Z0-9_-]+)?\.apps\.googleusercontent\.com", client):
            raise ValueError()
        if not re.fullmatch(r"[!-~]{0,1023}", secret):
            raise ValueError()
    except (ValueError, OSError, TypeError, KeyError, AttributeError):
        raise SystemExit("Expected a Google Cloud desktop client in PERSONOS_GOOGLE_DESKTOP_JSON.") from None
    info["PersonOSGoogleClientID"] = client
    if secret:
        info["PersonOSGoogleClientSecret"] = secret


if __name__ == "__main__":
    plist = Path(sys.argv[1])
    info = plistlib.loads(plist.read_bytes())
    configure(info, os.environ.get("PERSONOS_GOOGLE_DESKTOP_JSON"))
    plist.write_bytes(plistlib.dumps(info, sort_keys=False))
