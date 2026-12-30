"""Single-use, tool-free Codex App Server turns. The CLI owns ChatGPT authentication."""

from __future__ import annotations

import json
import os
import plistlib
import pwd
import re
import select
import stat
import subprocess
import tempfile
import time
from pathlib import Path
from uuid import UUID

ENDPOINT = "codex://chatgpt"
EXECUTABLE = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
MAX_LINE = 2 * 1024 * 1024
OVERRIDES = (
    'model_provider="openai"', 'history.persistence="none"', 'web_search="disabled"',
    'features.hooks=false', 'features.shell_tool=false', 'features.apps=false', 'features.plugins=false',
    'features.multi_agent=false', 'features.memories=false', 'memories.use_memories=false',
    'memories.generate_memories=false', 'mcp_servers={}', 'analytics.enabled=false',
    'otel.log_user_prompt=false', 'otel.exporter="none"', 'otel.trace_exporter="none"', 'notify=[]',
)


class Unavailable(Exception):
    """Only fixed issue codes may leave the transport."""

    def __init__(self, code="codex_unavailable"):
        super().__init__(code)
        self.code = code


def _library_id():
    # An isolated worker must be packaged inside the very app granting the
    # lease. A regular development build may run from an unpacked source tree.
    leased = os.getenv("PERSONOS_CODEX_LIBRARY_BUNDLE")
    script = Path(__file__).resolve(strict=True)
    contents = next((p for p in script.parents if p.name == "Contents" and p.parent.suffix == ".app"), None)
    if contents is None:
        if leased is not None:
            raise Unavailable()
        return None
    if script != contents / "Resources/SessionMemory/Scripts/session_memory/codex_session.py":
        raise Unavailable()
    plist = contents / "Info.plist"
    if plist.is_symlink() or not plist.is_file():
        raise Unavailable()
    with plist.open("rb") as source:
        bundle = plistlib.load(source)["CFBundleIdentifier"]
    prefix = "com.personos.library."
    if isinstance(bundle, str) and not bundle.startswith(prefix) and leased is None:
        return None
    if not isinstance(bundle, str) or not bundle.startswith(prefix) or bundle != leased:
        raise Unavailable()
    library = str(UUID(bundle.removeprefix(prefix)))
    if prefix + library != bundle:
        raise Unavailable()
    return library


def leased_home(support, archive):
    # Only the host verifies the fixed CLI's Developer ID. Independently bind
    # its HOME and the worker's two storage paths before opening the policy.
    try:
        home = Path(pwd.getpwuid(os.getuid()).pw_dir)
        if (not home.is_absolute() or home.resolve(strict=True) != home
                or os.getenv("PERSONOS_CODEX_HOME") != str(home) or os.getenv("HOME") != str(support)
                or "PERSONOS_HOME" in os.environ or "CFFIXED_USER_HOME" in os.environ):
            raise Unavailable()
        base = home / "Library/Application Support"
        library = _library_id()
        if library is None:
            if support != base / "PersonOS" or archive != home / ".kristal":
                raise Unavailable()
        else:
            if support != base / "PersonOS Libraries" / library or archive != support / ".kristal":
                raise Unavailable()
            for directory in (support.parent, support, archive):
                info = directory.lstat()
                if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077
                        or directory.resolve(strict=True) != directory):
                    raise Unavailable()
    except (OSError, KeyError, TypeError, ValueError, RuntimeError, plistlib.InvalidFileException) as exc:
        raise Unavailable() from exc
    return home


class Server:
    def __init__(self, child, connected, deadline):
        self.child = child
        self.connected = connected
        self.deadline = deadline
        self.buffer = bytearray()
        self.serial = 0
        os.set_blocking(child.stdin.fileno(), False)

    def wait(self, *, write=False):
        while self.connected():
            left = self.deadline - time.monotonic()
            if left <= 0:
                break
            reads, writes = ([], [self.child.stdin]) if write else ([self.child.stdout], [])
            ready, writable, _ = select.select(reads, writes, [], min(left, 0.25))
            if ready or writable:
                return
        raise Unavailable()

    def send(self, **message):
        data = memoryview(json.dumps(message, ensure_ascii=False).encode() + b"\n")
        while data:
            self.wait(write=True)
            try:
                data = data[os.write(self.child.stdin.fileno(), data):]
            except BlockingIOError:
                # macOS may report a writable pipe with too little space for
                # the next write. Recheck both deadline and cancellation.
                continue

    def read(self):
        while b"\n" not in self.buffer:
            self.wait()
            chunk = os.read(self.child.stdout.fileno(), 65536)
            if not chunk or len(self.buffer) + len(chunk) > MAX_LINE:
                raise Unavailable()
            self.buffer.extend(chunk)
        line, _, self.buffer = self.buffer.partition(b"\n")
        row = json.loads(line)
        if not isinstance(row, dict) or "error" in row:
            raise Unavailable()
        method = row.get("method")
        if method and "id" in row:
            # Never service tool, approval, authentication or file requests.
            raise Unavailable("codex_unsupported")
        if method == "account/updated" and row["params"].get("authMode") != "chatgpt":
            raise Unavailable("codex_login")
        if method in ("model/rerouted", "error"):
            raise Unavailable("codex_unsupported")
        if method in ("item/started", "item/completed"):
            if row["params"]["item"]["type"] not in ("userMessage", "reasoning", "agentMessage"):
                raise Unavailable("codex_unsupported")
        return row

    def call(self, method, **params):
        self.serial += 1
        self.send(id=self.serial, method=method, params=params)
        while True:
            row = self.read()
            if row.get("id") == self.serial:
                return row["result"]

    def account(self):
        result = self.call("account/read", refreshToken=False)
        if (result.get("requiresOpenaiAuth") is not True
                or (result.get("account") or {}).get("type") != "chatgpt"):
            raise Unavailable("codex_login")

    def prepare(self, cwd, instructions, expected):
        self.call("initialize", clientInfo=dict(name="personos", version="1"),
                  capabilities=dict(experimentalApi=True))
        self.send(method="initialized", params={})
        config = self.call("config/read", includeLayers=False, excludeOrigins=True)["config"]
        if (config.get("model_provider") != "openai"
                or config.get("forced_login_method") != "chatgpt"
                or config.get("openai_base_url")
                or config.get("chatgpt_base_url") not in (None, "https://chatgpt.com/backend-api/")
                or (config.get("model_providers") or {}).get("openai")):
            raise Unavailable("codex_unsupported")
        self.account()
        listed = self.call("model/list", modelProvider="openai")["data"]
        models = [m["model"] for m in listed if not m.get("hidden")
                  and (m.get("model") == expected if expected else m.get("isDefault"))]
        if len(models) != 1 or not re.fullmatch(r"[a-zA-Z0-9_.-]{1,96}", models[0]):
            raise Unavailable("codex_unsupported")
        model = models[0]
        response = self.call("thread/start", modelProvider="openai", model=model,
                             allowProviderModelFallback=False, ephemeral=True, cwd=cwd,
                             isolatedDynamicTools=True, dynamicTools=[], environments=[],
                             sandbox="read-only", approvalPolicy="never", baseInstructions=instructions,
                             developerInstructions="只返回符合本次会话阅读规则的 JSON 对象，不调用任何工具。")
        thread, sandbox = response["thread"], response["sandbox"]
        # Older hosts may silently ignore experimental fields. No private text
        # has been provided yet, so require explicit confirmation from the host.
        if (response.get("isolatedDynamicTools") is not True or response.get("instructionSources") != []
                or response.get("approvalPolicy") != "never" or sandbox.get("type") != "readOnly"
                or sandbox.get("networkAccess", False) is not False or thread.get("ephemeral") is not True
                or response.get("model") != model or response.get("modelProvider") != "openai"
                or thread.get("modelProvider") != "openai" or not thread.get("id")):
            raise Unavailable("codex_unsupported")
        return thread["id"], model

    def generate(self, thread, prompt, admit):
        self.account()
        admit()
        result = self.call("turn/start", threadId=thread, environments=[],
                           input=[dict(type="text", text=prompt)])
        turn = result["turn"]["id"]
        answer = None
        while True:
            event = self.read()
            params = event.get("params", {})
            if params.get("threadId") != thread:
                continue
            if event.get("method") == "item/completed" and params.get("turnId") == turn:
                item = params["item"]
                if item["type"] == "agentMessage" and item.get("phase") in (None, "final_answer"):
                    if answer is not None:
                        raise Unavailable()
                    answer = item["text"]
            if event.get("method") == "turn/completed":
                done = params["turn"]
                if (done.get("id") != turn or done.get("status") != "completed" or done.get("error")
                        or not isinstance(answer, str) or not 0 < len(answer) <= 65536):
                    raise Unavailable()
                return answer


def run(home, connected, instructions, *, expected=None, prompt=None, admit=None):
    """An explicit probe stops before turn/start. The normal path requires a fresh audit."""
    deadline = time.monotonic() + (18 if prompt is None else 90)
    if not connected():
        raise Unavailable()
    try:
        with tempfile.TemporaryDirectory(prefix="personos-codex-") as tmp:
            env = dict(HOME=str(home), PATH="/usr/bin:/bin", LANG="en_US.UTF-8", TMPDIR=tmp)
            command = [EXECUTABLE, "app-server", "--listen", "stdio://", "--log-dir", tmp,
                       "--forced-login-method", "chatgpt"]
            for override in OVERRIDES:
                command.extend(["-c", override])
            with subprocess.Popen(command, cwd=tmp, env=env, stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as child:
                try:
                    server = Server(child, connected, deadline)
                    thread, model = server.prepare(tmp, instructions, expected)
                    if prompt is None:
                        return model
                    if not expected or not admit:
                        raise Unavailable()
                    return server.generate(thread, prompt, admit)
                finally:
                    child.terminate()
                    try:
                        child.wait(timeout=0.5)
                    except subprocess.TimeoutExpired:
                        child.kill()
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RecursionError) as exc:
        raise Unavailable() from exc
