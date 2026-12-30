"""Import completed tasks from one selected Taskwarrior JSON array."""
from datetime import datetime
import json
import os
from pathlib import Path
import re
import stat
import sys
from uuid import UUID

# Hub stages all declared Python modules together, including its MIT publisher.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import publish


def read_export(path):
    if sys.platform == "darwin" and path.parts[1:2] in (("tmp",), ("var",)):
        path = Path("/private", *path.parts[1:])
    if not path.is_absolute() or ".." in path.parts or not path.name:
        raise ValueError

    # Open each component without following links, including swapped parents.
    flags = os.O_RDONLY | os.O_NOFOLLOW
    parent = os.open("/", flags | os.O_DIRECTORY)
    try:
        for part in path.parts[1:-1]:
            child = os.open(part, flags | os.O_DIRECTORY, dir_fd=parent)
            os.close(parent)
            parent = child
        fd = os.open(path.name, flags | os.O_NONBLOCK, dir_fd=parent)
    finally:
        os.close(parent)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= publish.MAX_BYTES:
            raise ValueError
        raw = stream.read(info.st_size + 1)
        if len(raw) != info.st_size or info.st_mtime_ns != os.fstat(fd).st_mtime_ns:
            raise ValueError
    tasks = json.loads(raw.decode("utf-8"), object_pairs_hook=publish.unique_fields)
    if not isinstance(tasks, list):
        raise ValueError
    return tasks


def records(tasks, account, source):
    for task in tasks:
        if not isinstance(task, dict) or task["status"] not in {
            "completed", "pending", "waiting", "recurring", "deleted"
        }:
            raise ValueError
        if task["status"] != "completed":
            continue
        project = task.get("project", "")
        if not isinstance(project, str) or not isinstance(task["uuid"], str):
            raise ValueError
        end = task["end"]
        if not re.fullmatch(r"[0-9]{8}T[0-9]{6}Z", end):
            raise ValueError
        # The short display number can change between exports. Keep the UUID.
        yield dict(source=source, account=account, id=str(UUID(task["uuid"])),
                   title="Completed" + (" · " + project if project else ""),
                   text=task["description"],
                   timestamp=datetime.strptime(end, "%Y%m%dT%H%M%SZ").isoformat() + "Z")


def pages(rows):
    # Keep each complete record together even when feed metadata expands the export.
    data = json.dumps(rows, ensure_ascii=False, separators=(",", ":")).encode()
    if len(data) > publish.MAX_BYTES and len(rows) > 1:
        middle = len(rows) // 2
        yield from pages(rows[:middle])
        yield from pages(rows[middle:])
    else:
        publish.batch(data)
        yield data


def collect(request):
    output = Path(request["output"])
    if not output.is_absolute() or ".." in output.parts:
        raise ValueError
    tasks = read_export(Path(request["input"]))
    rows = list(records(tasks, request["account"], request["id"]))
    # Hub gives each scan a fresh outbox. Validate all pages and global IDs
    # before exposing the first file, including a malformed final completion.
    if len(rows) > 10_000 or len({row["id"] for row in rows}) != len(rows):
        raise ValueError
    batches = [data for start in range(0, len(rows), 2000) for data in pages(rows[start:start + 2000])]
    for number, data in enumerate(batches, 1):
        publish.publish(output / f"tasks-{number:04d}.posfeed", data)


if __name__ == "__main__":
    try:
        collect(json.load(sys.stdin, object_pairs_hook=publish.unique_fields))
    except (ValueError, KeyError, TypeError, OSError, RecursionError):
        sys.exit("Check the selected Taskwarrior JSON export and the output folder.")
