"""On-device Kristal embedding provider. See docs/shared-retrieval.md."""
from __future__ import annotations

import http.client
import json
import math
import os
from pathlib import Path
import socket
import subprocess
from tempfile import TemporaryDirectory
import threading
import time


class _Connection(http.client.HTTPConnection):
    def __init__(self, path):
        super().__init__("localhost", timeout=12)
        self.path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.path)


class LocalEmbeddings:
    """Only the query gets the retrieval instruction. Use Qwen's MRL prefix before L2 normalization."""

    dim = 512
    model_id = "qwen3-embedding-0.6b-q8_0-06507c7b-last-512-v1"

    def __init__(self, support: Path):
        self.root = support / "Runtime/qwen3-embedding-0.6b-q8-b13800"
        self._process = None
        self._directory = None
        self._lock = threading.RLock()

    @property
    def installed(self):
        return (self.root / "model.gguf").is_file() and (self.root / "llama/llama-server").is_file()

    def warm(self):
        """Start the local server without sending any user text or a synthetic query."""
        with self._lock:
            if not self.installed:
                return False
            try:
                self._start()
                return True
            except (OSError, RuntimeError, ValueError, http.client.HTTPException):
                self.close()
                return False

    def _start(self):
        if self._process and self._process.poll() is None:
            return
        if not self.installed:
            raise FileNotFoundError("Install the local embedding model first")
        self.close()
        self._directory = TemporaryDirectory(prefix="po-embed-", dir="/tmp")
        self._socket = str(Path(self._directory.name) / "encoder.sock")
        # No TCP listener, no request log, no shell, no model hub or token environment.
        # Keep 2048 tokens per slot and bound the idle Metal KV allocation.
        args = [self.root / "llama/llama-server", "-m", self.root / "model.gguf",
                "--offline", "--embedding", "--pooling", "last", "--host", self._socket,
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
                        return
                except (OSError, http.client.HTTPException):
                    pass
            time.sleep(0.05)
        self.close()
        raise RuntimeError("Local embedding server did not start")

    def _http(self, verb, path, body=None):
        conn = _Connection(self._socket)
        try:
            conn.request(verb, path, body, {"Content-Type": "application/json"})
            response = conn.getresponse()
            if response.status != 200:
                raise OSError(f"Embedding status {response.status}")
            return json.loads(response.read(4_000_000))
        finally:
            conn.close()

    def _request(self, texts):
        with self._lock:
            self._start()
            body = json.dumps(dict(input=texts, encoding_format="float"), ensure_ascii=False).encode()
            return self._http("POST", "/v1/embeddings", body)["data"]

    def embed(self, texts, *, query=False, instruct=""):
        result = []
        for pos in range(0, len(texts), 16):
            batch = texts[pos:pos + 16]
            if query:
                batch = [f"Instruct: {instruct}\nQuery: {t}" if instruct else f"Query: {t}" for t in batch]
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
            if not isinstance(values, list) or len(values) != 1024:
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
