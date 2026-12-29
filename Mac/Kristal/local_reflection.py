"""On-device text inference using PersonOS's optional, preinstalled MLX runtime.

One network-isolated worker per batch. No model download, shell command,
prompt file, credentials, or provider fallback.
"""
from __future__ import annotations

from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import selectors
import subprocess
import sys
import tempfile

READER = "pursuits"
SANDBOX = "/usr/bin/sandbox-exec"
MAX_REPLY = 48 * 1024


def _paths(support):
    runtime = support / "Runtime" / "timem-video"
    return runtime / "vl/bin/python", runtime / "Qwen3-VL"


def version(support):
    """Include both the model files and prompt code in the reader generation."""
    from timem_reflection import REVISION

    python, weights = _paths(support)
    files = [python, weights / "config.json", weights / "tokenizer.json",
             weights / "model.safetensors"]
    if not Path(SANDBOX).is_file() or not os.access(python, os.X_OK):
        return None
    try:
        if any(not path.is_file() for path in files):
            return None
        files.extend(sorted(weights.glob("*template*")))
        fingerprint = [(p.name, p.stat().st_size, p.stat().st_mtime_ns) for p in files]
        for module in (Path(__file__), Path(__file__).with_name("timem_reflection.py"), Path(__file__).with_name("timem_pursuits.py")):
            fingerprint.append((module.name, hashlib.sha256(module.read_bytes()).hexdigest()))
    except OSError:
        return None
    return "mlx-local/" + hashlib.sha256((REVISION + repr(fingerprint)).encode()).hexdigest()


class LocalModel:
    def __init__(self, support, identity, folder):
        self.version = identity
        self.support = support
        self.folder = folder
        self.process = None

    def _start(self):
        python, weights = _paths(self.support)
        env = dict(HOME=self.folder, TMPDIR=self.folder, PATH="/usr/bin:/bin", LANG="en_US.UTF-8",
                   HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1",
                   TOKENIZERS_PARALLELISM="false")
        self.process = subprocess.Popen(
            [SANDBOX, "-p", "(version 1) (allow default) (deny network*)", str(python),
             "-IBu", str(Path(__file__).resolve()), str(weights.resolve())],
            env=env, cwd=self.folder, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, bufsize=0,
        )

    def generate(self, prompt, raw=None):
        if raw is not None or not 0 < len(prompt) <= 24000:
            raise ValueError("Expected bounded text")
        if not self.process:
            self._start()
        proc = self.process
        with selectors.DefaultSelector() as wait:
            wait.register(proc.stdin, selectors.EVENT_WRITE)
            data = memoryview((json.dumps(prompt, ensure_ascii=False) + "\n").encode())
            while data:
                if not wait.select(120):
                    raise TimeoutError("Model unavailable")
                n = os.write(proc.stdin.fileno(), data[:4096])
                data = data[n:]
            wait.unregister(proc.stdin)
            wait.register(proc.stdout, selectors.EVENT_READ)
            result = bytearray()
            while len(result) < MAX_REPLY:
                if not wait.select(150):
                    raise TimeoutError("Local inference timeout")
                part = os.read(proc.stdout.fileno(), min(4096, MAX_REPLY - len(result)))
                if not part:
                    break
                result.extend(part)
                if result.endswith(b"\n"):
                    output = json.loads(result)
                    if isinstance(output, str):
                        return output
                    break
        raise RuntimeError("Local inference failed")

    def close(self):
        if self.process:
            with self.process as proc:
                proc.stdin.close()
                try:
                    proc.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    proc.kill()


@contextmanager
def open_model(support):
    identity = version(support)
    if not identity:
        yield None
        return
    with tempfile.TemporaryDirectory() as tmp:
        model = LocalModel(support, identity, tmp)
        try:
            yield model
        finally:
            model.close()


def _serve(weights):
    # Keep stdout exclusively for the protocol even if a library prints a warning.
    with os.fdopen(os.dup(1), "wb") as replies:
        os.dup2(2, 1)
        from mlx_vlm import apply_chat_template, generate, load

        model, processor = load(weights, trust_remote_code=False)
        for line in sys.stdin.buffer:
            text = json.loads(line)
            prompt = apply_chat_template(processor, model.config, text, num_images=0)
            out = generate(model, processor, prompt, max_tokens=1024, temperature=0, verbose=False)
            replies.write((json.dumps(out.text, ensure_ascii=False) + "\n").encode())
            replies.flush()


if __name__ == "__main__":
    _serve(sys.argv[1])
