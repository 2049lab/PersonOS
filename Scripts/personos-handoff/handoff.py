"""Prepare a native reply or arguments for PersonOS context_read. No data access."""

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


def project_key(directory: Path) -> str:
    """Share a key across Git worktrees, never across unrelated same-name folders."""
    root = directory.resolve(strict=True)
    if not root.is_dir():
        raise ValueError("Expected a project directory")
    try:
        raw = subprocess.check_output(
            ["/usr/bin/git", "rev-parse", "--git-common-dir"], cwd=root,
            env={"PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0"},
            stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3,
        )
        common = (root / os.fsdecode(raw.removesuffix(b"\n"))).resolve(strict=True)
        root = common.parent if common.name == ".git" else common
    except subprocess.CalledProcessError:
        # Outside Git the agent supplies the workspace root, not a file or subfolder.
        pass
    label = re.sub(r"[^\w-]+", "-", unicodedata.normalize("NFC", root.name)).strip("-")[:40]
    suffix = hashlib.sha256(os.fsencode(root)).hexdigest()[:16]
    return f"{label or 'project'}-{suffix}"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="Current project directory")
    commands = parser.add_subparsers(dest="action", required=True)
    publish = commands.add_parser("prepare", help="Format the agent's next standalone assistant reply from stdin")
    publish.add_argument("writer", choices=["codex", "claude", "hermes"])
    request = commands.add_parser("request", help="Build arguments for the existing local context_read tool")
    request.add_argument("--since", type=float, help="Exclusive Unix timestamp of a previous approved handoff")
    request.add_argument("--limit", type=int, choices=range(1, 21), default=5)
    args = parser.parse_args()
    try:
        project = project_key(args.root)
    except (ValueError, OSError, subprocess.TimeoutExpired):
        parser.error("Cannot determine this project")
    if args.action == "prepare":
        body = sys.stdin.read(8001).strip()
        reply = f"#handoff/{args.writer}/{project}\n{body}"
        if not body or "#handoff/" in body or "\0" in body or len(reply) > 8000 or sys.stdin.read(1):
            parser.error("Use one new, non-empty update, without quoted handoffs, within 8000 characters")
        print(reply)
    else:
        query = "@personos/handoff:" + project
        if args.since is not None:
            if not math.isfinite(args.since) or not 0 <= args.since < 253402300800:
                parser.error("Invalid timestamp")
            query += f" since:{args.since}"
        print(json.dumps({"purpose": f"接续 {project} 的项目交接", "scope": "session",
                          "query": query, "limit": args.limit}, ensure_ascii=False))


if __name__ == "__main__":
    main()
