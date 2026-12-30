"""Build a small macOS test host from the checkout, without an app install."""

from __future__ import annotations

import json
import os
import platform
import select
import shlex
import subprocess
import sys
from contextlib import contextmanager, suppress
from pathlib import Path

from engine import ROOT

HERE = Path(__file__).resolve().parent
CONNECTOR = ROOT / "Hub/connectors/agent-access/plugins/personos-local/personos.py"


def source(path, start="", stop=""):
    """Take intact declarations between named anchors. Fail on source drift."""
    text = (ROOT / (path + ".swift")).read_text()
    if start:
        if text.count(start) != 1:
            raise ValueError(f"Check Swift boundary in {path}: {start}")
        text = text[text.index(start):]
    if stop:
        if text.count(stop) != 1:
            raise ValueError(f"Check Swift boundary in {path}: {stop}")
        text = text[:text.index(stop)]
    return text


def swift_sources():
    # The Mac app has no separate package for these types. Omit unrelated UI,
    # phone, story and write methods. Do not rewrite any included method.
    for path in ("Link/ContextTags", "Mac/Shared/Dialogue", "Mac/Shared/CodexPrompt",
                 "Mac/Shared/StoreUpgrade", "Mac/Shared/LibraryUpgrade", "Mac/Shared/ArchiveHealth", "Mac/Shared/KristalArchive",
                 "Mac/App/RetrievalOptions", "Mac/App/KristalSearchPipe", "Mac/Access/AgentHandoff", "Mac/Access/AgentSocket"):
        yield source(path)
    yield source("Link/LinkedMac", "enum LinkWire {", "    private static let queue =") + "}"
    yield source("Link/LinkedMac", "struct LinkedItem:", "struct LinkedRequest:")
    yield source("Link/LinkedMac", "struct LinkedAudit:", "/// A two-minute request")
    yield source("Link/LinkedMac", "struct LinkFailure:", "/// Do not pay")
    yield source("Hub/connectors/agent-sessions/mac/AgentSources", "enum LocalAgent:", "  var directory:") + "}"
    yield source("Mac/Access/AgentTrust", "struct AgentProof:", "/// The owner assigns")
    yield source("Mac/Shared/PhotoIndex")
    yield source("Mac/Shared/Library", stop="    private static func tracksRemoval")
    yield source("Mac/Shared/Library", "    static func decode(_ r:")
    yield source("Mac/App/Model", "enum Category:", "    var marker:") + "}"
    yield source("Mac/App/Model", "extension SQL {", "    // A status refresh")
    yield source("Mac/App/Model", "    let vectors = OriginalVectors()", "    /// A speculative")
    yield source("Mac/App/Model", "    private var photos:", "    private let fields =") + "}"
    yield source("Mac/App/Model", "enum Dates {", "    var session: LocalSession?")
    yield source("Mac/App/Model", "    var timeSource =", "    init(_ entry: LocalSession)")
    yield source("Mac/App/Model", "    var date: Date {", "    var media: Bool {")
    yield source("Mac/App/Model", "    var mediaNote =", "    var readingCitation:")
    yield source("Mac/App/Model", "    var videoTime:", "    var url: URL?")
    yield source("Mac/App/Model", "    init(_ c: Capture)", "extension SQL {")
    yield source("Mac/App/TimelineWindow", stop="    func accepts(_ event:") + "}"
    yield source("Mac/App/TimelineWindow", "struct TimelineVersion:", "struct TimelineWindow {")
    yield source("Mac/App/OriginalSearch", "struct OriginalText {", "enum OriginalResults {")
    yield source("Mac/App/SourceEvidence")
    yield source("Mac/App/PhotoVision", stop="struct PhotoPassage:")
    yield source("Mac/App/MediaEvidence", stop="extension Archive {")
    yield "extension LocalStore {" + source("Mac/App/MediaSearch", "    func sourceMedia(", "    func currentMediaMatch(") + "}"
    yield source("Mac/App/WorkerPackage", "enum WorkerSource:", "    private func receiptURL(") + "}"
    yield source("Mac/App/LibraryConnector", "extension WorkerSource {", "    var token:") + "}"
    yield source("Mac/App/SourceDirectory", "enum SourcePreference:", "    struct ScopeSettings:") + "}"
    yield source("Hub/connectors/weflow/mac/WeChatImport", "enum WeChatImport {", "    static var available:") + "}"
    yield source("Mac/App/WeChat", "struct WeChatMessage:", "struct WeChatMessages:")
    yield source("Mac/App/WeChatSearch", "enum WeChatSearch {", "struct WeChatMessageText:")
    yield source("Mac/App/ChatEvidence", "struct ChatEvidence:", "    @concurrent static func locate(") + "}"
    yield source("Mac/App/OriginalVectors", stop="        var label: String {")
    yield source("Mac/App/OriginalVectors", "        func citedTurn(in turns:", "    private struct StoryRequest:")
    yield source("Mac/App/OriginalVectors", "    private let pipe =", "    func story(")
    yield source("Mac/App/OriginalVectors", "    func context(")
    yield source("Mac/App/ChatEvidence", "extension OriginalVectors.Citation {")
    yield source("Mac/App/OriginalSearch", "enum OriginalResults {", "    static func originals(")
    yield source("Mac/App/OriginalSearch", "    static func ordered<", "extension LocalStore {")
    yield source("Mac/Access/ContextReader", stop="    func linkedItems(")
    yield source("Mac/Access/ContextReader", "    func linkedOriginals(", "    private func memoryEntries") + "}"
    yield "extension LocalStore {\n" + source("Mac/Access/ContextReader", "    func logDeviceAccess(", "private extension MemoryEntry")
    yield source("Mac/Access/AgentRetrieval", stop="    static func personalHost(") + "}"
    yield source("Mac/Access/AgentRetrieval", "enum AgentShortlist {")
    yield source("Mac/Access/AccessHistory", "enum AccessHistory {", "private struct AuditSearch:")
    yield (HERE / "TestHost.swift").read_text()


def build(folder):
    bundle = folder / "Fixture.swift"
    bundle.write_text("\n".join(swift_sources()))
    exe = folder / "host"
    env = dict(PATH="/usr/bin:/bin", HOME=str(folder), TMPDIR=str(folder))
    if os.environ.get("DEVELOPER_DIR"):
        env["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]
    subprocess.run(["/usr/bin/xcrun", "--sdk", "macosx", "swiftc", "-j", "2", "-parse-as-library", "-swift-version", "5",
                    "-target", platform.machine() + "-apple-macosx26.0", "-module-cache-path",
                    str(folder / "modules"), str(bundle), "-o", str(exe)], check=True, cwd=folder, env=env)
    resources = folder / "Resources"
    python = resources / "Runtime/Archive/bin/python3.11"
    python.parent.mkdir(parents=True, exist_ok=True)
    python.write_text("#!/bin/sh\nexec " + shlex.quote(sys.executable) + ' "$@"\n')
    python.chmod(0o700)
    if not (resources / "Kristal").exists():
        (resources / "Kristal").symlink_to(ROOT / "Mac/Kristal", target_is_directory=True)
    return exe


def receive(process, timeout=50):
    if not select.select([process.stdout], [], [], timeout)[0]:
        raise TimeoutError("No response from isolated process")
    line = process.stdout.readline()
    if not line:
        raise RuntimeError(f"Isolated process exited: {process.poll()}")
    return json.loads(line)


@contextmanager
def child(args, env):
    with subprocess.Popen(args, cwd=env["HOME"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            yield proc
        finally:
            with suppress(BrokenPipeError):
                proc.stdin.close()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()


@contextmanager
def agent(exe, home, settings):
    support = home / "support"
    env = dict(HOME=str(home), PERSONOS_HOME=str(support), PATH="/usr/bin:/bin", TMPDIR=str(home))
    with child([exe], dict(env, PERSONOS_EVAL_OPTIONS=json.dumps(settings))) as server:
        ready = receive(server)
        if not (support / "access.sock").is_socket():
            raise RuntimeError("No private test socket")
        with child([sys.executable, "-IB", CONNECTOR, "mcp", "--client", "ContextEval"], env) as mcp:
            def send(message):
                mcp.stdin.write(json.dumps(dict(jsonrpc="2.0", **message)).encode() + b"\n")
                mcp.stdin.flush()

            def call(i, method, **params):
                send(dict(id=i, method=method, params=params))
                reply = receive(mcp)
                if reply.get("id") != i or "error" in reply:
                    raise RuntimeError(reply)
                return reply["result"]

            call(1, "initialize", protocolVersion="2025-11-25", clientInfo={"name": "ContextEval"})
            send(dict(method="notifications/initialized"))
            serial = 1

            def read(question, decision="all", **context):
                nonlocal serial
                serial += 1
                args = dict(purpose="eval-" + decision, query=question, scope="all", limit=5, **context)
                data = call(serial, "tools/call", name="context_read", arguments=args)
                result = data["structuredContent"]
                if result != json.loads(data["content"][0]["text"]):
                    raise ValueError("MCP content disagrees with structuredContent")
                if result["status"] != ("denied" if decision == "deny" else "approved"):
                    raise ValueError(f"Unexpected MCP status: {result['status']}")
                return result["items"]

            yield ready, read


def generate(exe, home, inputs):
    """No tool calls or session history. Send each prompt to a new on-device session."""
    env = dict(HOME=str(home), PATH="/usr/bin:/bin", TMPDIR=str(home))
    responses, errors = {}, {}
    with child([exe, "--generate"], env) as process:
        state = receive(process)
        if state.get("unavailable"):
            return {}, {"model": "unavailable"}
        if not state.get("ready"):
            raise RuntimeError("Missing model readiness signal")
        for key, request in inputs.items():
            process.stdin.write(json.dumps(request).encode() + b"\n")
            process.stdin.flush()
            result = receive(process, timeout=120)
            if "text" in result:
                responses[key] = result["text"]
            else:
                errors[key] = result["error"]
    return responses, errors
