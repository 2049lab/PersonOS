"""Format a handoff, build local MCP arguments or query an explicitly selected paired Node."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import unicodedata
from urllib.parse import urlsplit


def git(root: Path, *args: str) -> str:
    raw = subprocess.check_output(
        ["/usr/bin/git", *args], cwd=root,
        env={"PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0", "GIT_CONFIG_NOSYSTEM": "1"},
        stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3,
    )
    return os.fsdecode(raw.removesuffix(b"\n"))


def repository_id(remote: str) -> str:
    """Normalize SSH and HTTPS locally. Never pass a remote URL, user or token to the receiver."""
    if "://" not in remote:
        match = re.fullmatch(r"(?:[^/@:]+@)?([^/:]+):(.+)", remote)
        if not match:
            return ""
        remote = f"ssh://{match[1]}/{match[2]}"
    url = urlsplit(remote)
    if url.scheme not in ("https", "http", "ssh", "git") or not url.hostname:
        return ""
    path = url.path.strip("/").removesuffix(".git")
    if not path or any(component in ("", ".", "..") for component in path.split("/")):
        raise ValueError("Invalid origin")
    port = url.port
    default = {"https": 443, "http": 80, "ssh": 22, "git": 9418}[url.scheme]
    host = url.hostname.lower() + (f":{port}" if port and port != default else "")
    return "git-" + hashlib.sha256(f"git/{host}/{path}".encode()).hexdigest()[:24]


def project_key(directory: Path, local: bool = False) -> str:
    """Share a project across clones, otherwise keep the original local directory key."""
    root = directory.resolve(strict=True)
    if not root.is_dir():
        raise ValueError("Expected a project directory")
    try:
        common = (root / git(root, "rev-parse", "--git-common-dir")).resolve(strict=True)
        if not local:
            try:
                key = repository_id(git(root, "config", "--local", "--get", "remote.origin.url"))
            except subprocess.CalledProcessError as error:
                if error.returncode != 1:
                    raise ValueError("Cannot read origin") from error
            else:
                if key:
                    return key
        root = common.parent if common.name == ".git" else common
    except subprocess.CalledProcessError:
        # Outside Git the agent supplies the workspace root, not a file or subfolder.
        pass
    label = re.sub(r"[^\w-]+", "-", unicodedata.normalize("NFC", root.name)).strip("-")[:40]
    suffix = hashlib.sha256(os.fsencode(root)).hexdigest()[:16]
    return f"{label or 'project'}-{suffix}"


def serve_hermes(connector: Path) -> None:
    """Use the existing local MCP adapter, including its approval and cancellation logic."""
    if connector.name != "personos.py" or not connector.is_file() or not connector.with_name("access.py").is_file():
        raise SystemExit("Expected the PersonOS local MCP connector (personos.py and access.py)")
    sys.path.insert(0, str(connector.absolute().parent))
    from personos import MCP, MODERN

    class HermesMCP(MCP):
        def complete(self, rid, data, version):
            # Hermes validates cache metadata on modern tools/list. Never
            # advertise caching for a tool result or an approval decision.
            if version == MODERN and "tools" in data:
                data = {"cacheScope": "private", "ttlMs": 60000, **data}
            super().complete(rid, data, version)

    HermesMCP("Hermes").serve()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="Current project directory")
    keys = parser.add_mutually_exclusive_group()
    keys.add_argument("--project", help="Explicit shared project key when clones have no common origin")
    keys.add_argument("--local", action="store_true", help="Use the original path-based key only")
    commands = parser.add_subparsers(dest="action", required=True)
    mcp = commands.add_parser("hermes-mcp", help="Serve the existing local context_read tool for Hermes over stdio")
    mcp.add_argument("--connector", type=Path, help="Path to a trusted PersonOS local personos.py")
    publish = commands.add_parser("prepare", help="Format the agent's next standalone assistant reply from stdin")
    publish.add_argument("writer", choices=["codex", "claude", "hermes"])
    withdraw = commands.add_parser("withdraw", help="Withdraw this session's previous project handoff")
    withdraw.add_argument("writer", choices=["codex", "claude", "hermes"])
    request = commands.add_parser("request", help="Build arguments for the existing local context_read tool")
    node = commands.add_parser("node", help="Read from an already authorized standalone PersonOS Node")
    node.add_argument("receiver", choices=["codex", "claude", "hermes"])
    node.add_argument("--executable", default="personos-node", help="Installed Node CLI")
    for read in (request, node):
        read.add_argument("--since", type=float, help="Exclusive Unix timestamp of a previous approved handoff")
        read.add_argument("--limit", type=int, choices=range(1, 21), default=5)
    args = parser.parse_args()
    if args.action == "hermes-mcp":
        repo = Path(__file__).resolve().parent.parent.parent
        serve_hermes(args.connector or repo / "Hub/connectors/agent-access/plugins/personos-local/personos.py")
        return
    try:
        project = args.project if args.project is not None else project_key(args.root, args.local)
        if not re.fullmatch(r"\w[\w-]*(/\w[\w-]*){0,15}", project) or len(project.encode("utf-16-le")) > 320:
            raise ValueError("Invalid project")
    except (ValueError, OSError, subprocess.TimeoutExpired):
        parser.error("Cannot determine this project")
    if args.action == "withdraw":
        print(f"#handoff/{args.writer}/{project}\n!withdraw")
    elif args.action == "prepare":
        body = sys.stdin.read(8001).strip()
        reply = f"#handoff/{args.writer}/{project}\n{body}"
        if not body or body == "!withdraw" or "#handoff/" in body or "\0" in body or len(reply) > 8000 or sys.stdin.read(1):
            parser.error("Use one new, non-empty update, without quoted handoffs, within 8000 characters")
        print(reply)
    else:
        query = "@personos/handoff:" + project
        if args.since is not None:
            if not math.isfinite(args.since) or not 0 <= args.since < 253402300800:
                parser.error("Invalid timestamp")
            query += f" since:{args.since}"
        if args.action == "node":
            try:
                result = subprocess.run([args.executable, "library", "handoff", args.receiver, query, str(args.limit)],
                                        stdin=subprocess.DEVNULL, timeout=30)
            except (OSError, subprocess.TimeoutExpired):
                parser.error("Paired Node is unavailable")
            raise SystemExit(result.returncode)
        print(json.dumps({"purpose": f"接续 {project} 的项目交接", "scope": "session",
                          "query": query, "limit": args.limit}, ensure_ascii=False))


if __name__ == "__main__":
    main()
