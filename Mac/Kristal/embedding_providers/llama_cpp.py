"""On-device Kristal embedding provider. See docs/shared-retrieval.md."""
from __future__ import annotations

import hashlib
import http.client
import json
import math
import os
import socket
import subprocess
import threading
import time
from pathlib import Path
from tempfile import TemporaryDirectory

from . import identity, signature
from .profile import BUNDLED, DEFAULT, Profile


class _StatusError(OSError):
    """The server replied but rejected this request."""


class _Connection(http.client.HTTPConnection):
    def __init__(self, path):
        super().__init__("localhost", timeout=12)
        self.path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.path)


class LlamaCpp:
    """One immutable profile and a private, offline llama.cpp process per worker."""

    provider = "llama_cpp"
    configuration_error = None

    def __init__(self, support: Path, options: dict, stamp: tuple[int, ...] | None):
        self.root = support / "Runtime"
        self._stamp = stamp
        self.default = stamp is None
        self.profile = DEFAULT if self.default else Profile.load(options)
        self.dim = self.profile.projection
        self.minimum = self.profile.minimum
        self.margin = self.profile.margin
        self.model_id = self.profile.model_id
        self.weights = self.root / self.profile.model
        legacy = self.root / BUNDLED / "llama/llama-server"
        server = self.root / "llama/llama-server"
        primary, fallback = (legacy, server) if self.default else (server, legacy)
        self.server = fallback if not primary.exists() and fallback.exists() else primary
        self._verified = None
        self._server_id = None
        self._process = None
        self._directory = None
        self._lock = threading.RLock()

    def _identity(self, path: Path):
        parent = path.parent
        while parent != self.root:
            if parent.is_symlink():
                raise ValueError("Unexpected embedding directory link")
            parent = parent.parent
        if self.root.is_symlink() or identity(self.root / "embeddings.json") != self._stamp:
            raise ValueError("Embedding settings changed")
        return identity(path)

    @property
    def installed(self):
        if self.configuration_error:
            return False
        try:
            weights, server = self._identity(self.weights), self._identity(self.server)
            if ((self._verified and self._verified != weights)
                    or (self._server_id and self._server_id != server)):
                self.configuration_error = "Embedding files changed"
                return False
            return bool(weights and server and os.access(self.server, os.X_OK))
        except (OSError, ValueError):
            self.configuration_error = "Unsafe or changed embedding files"
            return False

    def verify_weights(self):
        """Hash once before attaching a persistent index or starting any model."""
        with self._lock:
            if self.configuration_error:
                return False
            try:
                before = self._identity(self.weights)
                if not before:
                    return False
                if self._verified == before:
                    return True
                digest = hashlib.sha256()
                fd = os.open(self.weights, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
                with os.fdopen(fd, "rb") as stream:
                    if signature(os.fstat(stream.fileno())) != before:
                        raise ValueError("Model changed")
                    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                        digest.update(chunk)
                if digest.hexdigest() != self.profile.sha256 or self._identity(self.weights) != before:
                    raise ValueError("Model checksum failed")
                self._verified = before
                return True
            except (ValueError, OSError):
                self.configuration_error = "Invalid local embedding weights"
                return False

    def verify(self):
        with self._lock:
            if not self.installed or not self.verify_weights():
                return False
            try:
                self._server_id = self._identity(self.server)
                return self.installed
            except (OSError, ValueError):
                return False

    def warm(self):
        """Start the local server without sending any user text or a synthetic query."""
        with self._lock:
            try:
                self._start()
                return True
            except (OSError, RuntimeError, ValueError, http.client.HTTPException):
                return False

    def _start(self):
        if not self.verify():
            self.close()
            raise FileNotFoundError("Verify the local embedding model first")
        if self._process and self._process.poll() is None:
            return
        self.close()
        try:
            self._launch()
        except BaseException:
            # A live child is reusable only after a successful health check.
            self.close()
            raise

    def _launch(self):
        self._directory = TemporaryDirectory(prefix="po-embed-", dir="/tmp")
        self._socket = str(Path(self._directory.name) / "encoder.sock")
        # No TCP listener, no request log, no shell, no model hub or token environment.
        # Keep 2048 tokens per slot and bound the idle Metal KV allocation.
        args = [self.server, "-m", self.weights,
                "--offline", "--embedding", "--pooling", self.profile.pooling, "--host", self._socket,
                "--no-webui", "--log-disable", "--no-warmup", "--no-cache-prompt", "--timeout", "15",
                "-np", "2", "-c", "4096", "-b", "2048", "-ub", "2048", "-t", "4"]
        self._process = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                         stderr=subprocess.DEVNULL, cwd=self._directory.name,
                                         env={"PATH": "/usr/bin:/bin", "HOME": self._directory.name,
                                              "TMPDIR": self._directory.name, "LANG": "en_US.UTF-8"})
        deadline = time.monotonic() + 25
        while self._process.poll() is None and time.monotonic() < deadline:
            if os.path.exists(self._socket):
                try:
                    response = self._http("GET", "/health")
                    if isinstance(response, dict) and response.get("status") == "ok":
                        if self.installed:
                            return
                        break
                except (OSError, http.client.HTTPException):
                    pass
            time.sleep(0.05)
        raise RuntimeError("Local embedding server did not start")

    def _http(self, verb, path, body=None):
        conn = _Connection(self._socket)
        try:
            conn.request(verb, path, body, {"Content-Type": "application/json"})
            response = conn.getresponse()
            if response.status != 200:
                raise _StatusError(f"Embedding status {response.status}")
            return json.loads(response.read(4_000_000))
        finally:
            conn.close()

    def _request(self, texts):
        with self._lock:
            self._start()
            body = json.dumps(dict(input=texts, encoding_format="float"), ensure_ascii=False).encode()
            try:
                result = self._http("POST", "/v1/embeddings", body)["data"]
            except _StatusError:
                raise
            except (OSError, http.client.HTTPException):
                # Let this call fall back to text. Recheck a fresh server on the next call.
                self.close()
                raise
            if not self.installed:
                self.close()
                raise OSError("Embedding profile changed during inference")
            return result

    def embed(self, texts, *, query=False, instruct=""):
        result = []
        for pos in range(0, len(texts), 16):
            batch = [self.profile.render(text, query, instruct) for text in texts[pos:pos + 16]]
            try:
                result.extend(self._vectors(self._request(batch), len(batch)))
            except http.client.HTTPException:
                raise OSError("Local embedding transport failed") from None
            except (KeyError, TypeError, OverflowError, ValueError):
                raise ValueError("Invalid local embedding response") from None
        return result

    def _vectors(self, rows, count):
        if not isinstance(rows, list) or len(rows) != count:
            raise ValueError("Unexpected embedding count")
        for i, row in enumerate(sorted(rows, key=lambda entry: entry["index"])):
            if type(row["index"]) is not int or row["index"] != i:
                raise ValueError("Missing or duplicate local embeddings")
            values = row["embedding"]
            if (not isinstance(values, list) or len(values) != self.profile.dimensions
                    or any(type(x) not in (int, float) or not math.isfinite(x) for x in values)):
                raise ValueError("Unexpected model dimension")
            vec = values[:self.dim]
            norm = math.hypot(*vec)
            if not norm or not math.isfinite(norm):
                raise ValueError("Invalid embedding")
            yield [x / norm for x in vec]

    def close(self):
        with self._lock:
            if self._process:
                self._process.terminate()
                try:
                    self._process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    self._process.kill()
                    self._process.wait()
                self._process = None
            if self._directory:
                self._directory.cleanup()
                self._directory = None
