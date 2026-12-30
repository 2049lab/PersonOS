"""Private owner decisions, independent of disposable projection and model caches.

Replace with a complete revision via stdin. Removing an entry undoes that decision.
Only opaque account, mention and passage keys can be addressed, never display names.
"""

from __future__ import annotations

import json
import os
import re
import stat
import tempfile
from pathlib import Path

_LIMIT = 1_000_000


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
            or rules["version"] != 1 or rules.keys() - {"version", "people", "projects"}):
        raise ValueError("Unknown attribution format")
    people, projects = rules.get("people", {}), rules.get("projects", {})
    if not isinstance(people, dict) or not isinstance(projects, dict):
        raise ValueError("Expected keyed corrections")
    for key, value in people.items():
        if not re.fullmatch("[a-f0-9]{64}", key):
            raise ValueError("Expected a person key")
        if value is None:  # Hide an account or a source-scoped mention.
            continue
        if not isinstance(value, dict) or len(value) != 1:
            raise ValueError("Expected a single person correction")
        if _label(value.get("title")):
            continue
        target = value.get("sameAs")
        # No cycles, indirect joins or joins onto hidden accounts.
        if (not isinstance(target, str) or not re.fullmatch("[a-f0-9]{64}", target)
                or target == key):
            raise ValueError("Invalid account link")
        if target in people and (not isinstance(people[target], dict) or "title" not in people[target]):
            raise ValueError("Only direct account links are supported")
    for key, value in projects.items():
        if not re.fullmatch("[a-f0-9]{24}", key) or (value is not None and not _label(value)):
            raise ValueError("Invalid passage correction")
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


def replace(support, raw):
    _parse(raw)
    directory = support / "Insights"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    if directory.is_symlink():
        raise PermissionError("Unexpected attribution directory")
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
