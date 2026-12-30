"""A busy local index must not kill the browser host at startup."""
import json
import os
from pathlib import Path
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time

origin = "chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/"
message = json.dumps({"v": 1, "action": "ping"}).encode()
with tempfile.TemporaryDirectory() as folder:
    db = sqlite3.connect(Path(folder) / "PersonOS.sqlite3")
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("BEGIN IMMEDIATE")
    env = {**os.environ, "PERSONOS_HOME": folder}
    env.pop("PERSONOS_MEDIA", None)
    with subprocess.Popen([sys.argv[1], origin], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            proc.stdin.write(struct.pack("<I", len(message)) + message)
            proc.stdin.flush()
            time.sleep(4.75)  # Past the first SQLite busy timeout.
        finally:
            db.rollback()
            db.close()
        reply, _ = proc.communicate(timeout=15)
        assert proc.returncode == 0 and json.loads(reply[4:])["ok"]
        print("PASS  Browser host retries opening the library after startup contention")
