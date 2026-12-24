"""Run one isolated client check with a disposable loopback relay. No Apple requests."""
from __future__ import annotations

import contextlib
import os
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from urllib.request import urlopen

from Relay.store import Store


def run(command: list[str]) -> int:
    with tempfile.TemporaryDirectory() as temp, socket.socket() as server, socket.socket() as unreachable:
        store = Store(Path(temp))
        server.bind(("127.0.0.1", 0))
        unreachable.bind(("127.0.0.1", 0))
        origin = f"http://127.0.0.1:{server.getsockname()[1]}"
        daemon = subprocess.Popen(
            [sys.executable, "-B", "-m", "uvicorn", "Relay.Tests.gateway:app", "--fd", str(server.fileno()),
             "--no-access-log", "--log-level", "error"],
            env={"PERSONOS_RELAY_DIR": temp, "HOME": temp, "PATH": "/usr/bin:/bin"},
            pass_fds=(server.fileno(),),
        )
        try:
            for _ in range(150):
                if daemon.poll() is not None:
                    raise RuntimeError("Relay stopped")
                try:
                    with urlopen(origin + "/livez", timeout=0.3) as reply:
                        if reply.status == 200:
                            break
                except OSError:
                    time.sleep(0.1)
            else:
                raise RuntimeError("Timed out starting relay")
            result = subprocess.run(command, env=dict(os.environ, PERSONOS_TEST_RELAY=origin,
                PERSONOS_TEST_RELAY_INVITE=store.invite(), PERSONOS_TEST_OFFLINE_PORT=str(unreachable.getsockname()[1])))
            if result.returncode:
                return result.returncode
            with contextlib.closing(store.open()) as db:
                if db.execute("SELECT count(*) FROM message").fetchone()[0]:
                    raise RuntimeError("Messages were not drained")
                if db.execute("SELECT count(*) FROM channel").fetchone()[0]:
                    raise RuntimeError("Channel still present after disconnection")
            return 0
        finally:
            daemon.terminate()
            daemon.wait(timeout=8)


if __name__ == "__main__":
    raise SystemExit(run(sys.argv[1:]))
