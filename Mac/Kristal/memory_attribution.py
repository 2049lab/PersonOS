"""Private owner decisions, independent of disposable projection and model caches.

Replace with a complete revision via stdin. Removing an entry undoes that decision.
Only opaque account, mention and passage keys can be addressed, never display names.
"""

from __future__ import annotations

import fcntl
import json
import os
import re
import stat
import tempfile
from contextlib import contextmanager
from pathlib import Path

_LIMIT = 1_000_000


def person_name(value):
    if not isinstance(value, str):
        return ""
    value = " ".join(value.split())
    if not 1 < len(value) <= 40 or not value.isprintable() or re.search(
        r"机器人|通知|助手|服务号|系统消息|bot\b|群公告|^\d+$", value, re.I
    ):
        return ""
    return value


def _unique(items):
    result = dict(items)
    if len(result) != len(items):
        raise ValueError("Duplicate attribution key")
    return result


def _label(value):
    return (isinstance(value, str) and 0 < len(value) <= 64 and value.isprintable()
            and value.strip() == value)


def _parse(raw):
    if len(raw) > _LIMIT:
        raise ValueError("Oversized attribution file")
    rules = json.loads(raw, object_pairs_hook=_unique)
    if (not isinstance(rules, dict) or type(rules.get("version")) is not int
            or rules["version"] != 1 or rules.keys() - {"version", "people", "projects", "apart", "undo"}):
        raise ValueError("Unknown attribution format")
    people, projects = rules.get("people", {}), rules.get("projects", {})
    if not isinstance(people, dict) or not isinstance(projects, dict):
        raise ValueError("Expected keyed corrections")
    for key, value in people.items():
        if not re.fullmatch("[a-f0-9]{64}", key):
            raise ValueError("Expected a person key")
        if value is None:  # Hide an account or a source-scoped mention.
            continue
        if not isinstance(value, dict) or not value or value.keys() - {"title", "sameAs"}:
            raise ValueError("Expected a person correction")
        # A member can keep its previous display name while grouped. Its name
        # is used again only if the account is independently visible.
        if "title" in value and not _label(value["title"]):
            raise ValueError("Invalid display name")
        if "sameAs" not in value:
            continue
        target = value.get("sameAs")
        # No cycles, indirect joins or joins onto hidden accounts.
        if (not isinstance(target, str) or not re.fullmatch("[a-f0-9]{64}", target)
                or target == key):
            raise ValueError("Invalid account link")
        if target in people and (not isinstance(people[target], dict) or "sameAs" in people[target]):
            raise ValueError("Only direct account links are supported")
    apart = rules.get("apart", [])
    if (not isinstance(apart, list) or any(not isinstance(k, str) or not re.fullmatch("[a-f0-9]{128}", k)
                                          or k[:64] >= k[64:] for k in apart)):
        raise ValueError("Invalid account separation")
    for key in apart:
        left, right = key[:64], key[64:]
        if (people.get(left) or {}).get("sameAs", left) == (people.get(right) or {}).get("sameAs", right):
            raise ValueError("Contradictory account link")
    for key, value in projects.items():
        if not re.fullmatch("[a-f0-9]{24}", key) or (value is not None and not _label(value)):
            raise ValueError("Invalid passage correction")
    if "undo" in rules:
        previous = rules["undo"]
        if not isinstance(previous, dict) or "undo" in previous:
            raise ValueError("Invalid undo record")
        _parse(json.dumps(previous, ensure_ascii=False).encode())
    return rules


def load(support):
    path = support / "Insights" / "Attribution.json"
    if path.parent.is_symlink():
        raise PermissionError("Unexpected attribution directory")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return {}
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.getuid():
            raise PermissionError("Expected private owner corrections")
        return _parse(stream.read(_LIMIT + 1))


@contextmanager
def locked(support):
    directory = support / "Insights"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    if directory.is_symlink():
        raise PermissionError("Unexpected attribution directory")
    fd = os.open(directory / ".attribution.lock", os.O_CREAT | os.O_NOFOLLOW | os.O_RDWR, 0o600)
    with os.fdopen(fd, "r+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield directory


def replace(support, raw):
    with locked(support) as directory:
        write_locked(directory, raw)


def write_locked(directory, raw):
    _parse(raw)
    with tempfile.NamedTemporaryFile(dir=directory, delete=False) as stream:
        temp = Path(stream.name)
        try:
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())
            temp.replace(directory / "Attribution.json")
        finally:
            temp.unlink(missing_ok=True)


if __name__ == "__main__":
    import argparse
    import sys

    parser = argparse.ArgumentParser(description="Replace the local attribution rules with JSON from stdin")
    parser.add_argument("--support", type=Path, required=True)
    replace(parser.parse_args().support, sys.stdin.buffer.read(_LIMIT + 1))
