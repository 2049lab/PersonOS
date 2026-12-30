# MIT License
#
# Copyright (c) 2026 PersonOS contributors
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
"""Publish one JSON object or array from stdin as a complete local PersonOS snapshot."""
from __future__ import annotations

import argparse
from datetime import datetime
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import stat
import sys
import unicodedata

MAX_BYTES = 8 * 1024 * 1024
FIELDS = {"source", "account", "id", "title", "text", "timestamp"}
TIMESTAMP = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])")


class FeedError(ValueError):
    """Fixed messages keep record contents out of scheduler logs."""


def unique_fields(pairs):
    row = dict(pairs)
    if len(row) != len(pairs):
        raise FeedError("Repeated field in JSON object.")
    return row


def batch(data: bytes) -> tuple[list[dict], tuple[str, str]]:
    if len(data) > MAX_BYTES:
        raise FeedError("Input exceeds 8 MiB.")
    rows = json.loads(data.decode("utf-8"), object_pairs_hook=unique_fields)
    if isinstance(rows, dict):
        rows = [rows]
    if not isinstance(rows, list) or not 1 <= len(rows) <= 2000:
        raise FeedError("Supply one record or an array of 1 to 2,000 records.")
    seen = set()
    for index, row in enumerate(rows, 1):
        if (not isinstance(row, dict) or row.keys() != FIELDS or
                not all(isinstance(v, str) and v.strip() and "\0" not in v for v in row.values())):
            raise FeedError(f"Row {index} requires exactly six nonempty string fields.")
        if not re.fullmatch("[a-z][a-z0-9_-]{0,63}", row["source"]):
            raise FeedError(f"Invalid source in row {index}.")
        for key in ("account", "id", "title"):
            if len(row[key].encode()) > 512 or any(unicodedata.category(c) in ("Cc", "Cf") for c in row[key]):
                raise FeedError(f"Invalid {key} in row {index}.")
        if len(f"[{row['source']}]\n{row['text']}".encode()) > 512 * 1024:
            raise FeedError(f"Text in row {index} exceeds the record limit.")
        if not TIMESTAMP.fullmatch(row["timestamp"]):
            raise FeedError(f"Use whole seconds and a time zone in row {index}.")
        datetime.fromisoformat(row["timestamp"])
        scope = row["source"], unicodedata.normalize("NFC", row["account"])
        if index == 1:
            owner = scope
        if scope != owner:
            raise FeedError("Use a separate output file for each source and account.")
        identifier = unicodedata.normalize("NFC", row["id"])
        if identifier in seen:
            raise FeedError(f"Duplicate record ID in row {index}.")
        seen.add(identifier)
    return rows, owner


def open_folder(path: Path) -> int:
    # Pin each directory so a symlink or a parent rename cannot redirect the write.
    path = path.absolute()
    if sys.platform == "darwin" and path.parts[1:2] in (("tmp",), ("var",)):
        path = Path("/private", *path.parts[1:])
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open("/", flags)
    try:
        for part in path.parts[1:]:
            child = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = child
        fcntl.flock(fd, fcntl.LOCK_EX)
        return fd
    except BaseException:
        os.close(fd)
        raise


def publish(output: Path, data: bytes) -> int:
    if output.name.startswith(".") or output.suffix != ".posfeed":
        raise FeedError("Choose a visible .posfeed filename.")
    rows, owner = batch(data)
    payload = json.dumps(rows, ensure_ascii=False, separators=(",", ":")).encode()
    if len(payload) > MAX_BYTES:
        raise FeedError("Output exceeds 8 MiB.")
    folder = open_folder(output.parent)
    try:
        try:
            previous = os.open(output.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
        except FileNotFoundError:
            pass
        else:
            with os.fdopen(previous, "rb") as stream:
                info = os.fstat(stream.fileno())
                if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                    raise FeedError("Choose an ordinary unlinked file.")
                _, old_owner = batch(stream.read(MAX_BYTES + 1))
                if old_owner != owner:
                    raise FeedError("This file belongs to another source or account. Choose a new filename.")
        name = ".pending-" + secrets.token_hex(12)
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=folder)
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(payload)
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(name, output.name, src_dir_fd=folder, dst_dir_fd=folder)
        except BaseException:
            os.unlink(name, dir_fd=folder)
            raise
    finally:
        os.close(folder)
    return len(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="A .posfeed file in an existing dedicated folder")
    try:
        count = publish(parser.parse_args().output, sys.stdin.buffer.read(MAX_BYTES + 1))
    except FeedError as exc:
        sys.exit(str(exc))
    except (ValueError, RecursionError):
        sys.exit("Check JSON, UTF-8 and timestamps in the input and any existing snapshot.")
    except OSError:
        sys.exit("Check the output folder, permissions and file links.")
    print(f"Published {count} records.")


if __name__ == "__main__":
    main()
