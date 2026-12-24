"""Use the real HTTP service with no local .env, existing state or external endpoint."""
import os
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path
from urllib.request import urlopen


def main():
    source, temp = map(Path, sys.argv[1:])
    shutil.copytree(source, temp / "backend",
                    ignore=shutil.ignore_patterns(".env*", "__pycache__", "tests", "*.log", "*.sqlite*"))
    os.chdir(temp)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        url = f"http://127.0.0.1:{sock.getsockname()[1]}"
        server = subprocess.Popen(
            [sys.executable, "-IB", "-m", "uvicorn", "--app-dir", str(temp), "backend.app.server:app",
             "--fd", str(sock.fileno()), "--no-access-log", "--log-level", "error"],
            pass_fds=(sock.fileno(),), stdout=subprocess.DEVNULL,
        )
        try:
            for _ in range(100):
                if server.poll() is not None:
                    raise RuntimeError("could not start isolated backend")
                try:
                    with urlopen(url + "/livez", timeout=0.2) as response:
                        if response.status == 200:
                            break
                except OSError:
                    time.sleep(0.1)
            else:
                raise RuntimeError("timed out starting backend")
            subprocess.run([str(temp / "CloudCheck"), url + "/client"], check=True, timeout=60)
        finally:
            server.terminate()
            server.wait(timeout=8)


if __name__ == "__main__":
    main()
