"""Measure worker startup and complete index reads on a disposable synthetic archive."""
import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time

WORKER = Path(__file__).resolve().parents[1] / "Mac/Kristal/archive.py"


def measure(worker: Path, home: str, count: int, repeats: int) -> None:
    start = time.perf_counter()
    with subprocess.Popen(
        [sys.executable, "-IB", worker, home], cwd=worker.parent,
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        env=dict(HOME=home, PATH="/usr/bin:/bin", LANG="en_US.UTF-8"),
    ) as process:
        def call(**query):
            print(json.dumps(query), file=process.stdin, flush=True)
            result = json.loads(process.stdout.readline())
            if "error" in result:
                raise RuntimeError(result["error"])
            return result

        assert call(op="page")["total"] == 0
        startup = time.perf_counter() - start
        for i in range(count):
            row = dict(id=f"demo-{i}", kind="journal", url="", title="Notes", text="Sample text. " * 50,
                       source="Manual", created=1780201012.7+i, updated=1780201013.2+i, attachment="",
                       tags=["topic"], note="", html="", anchor="")
            saved = call(op="put", capture=row, channel="manual")
            assert saved["rows"][0]["capture"]["id"] == row["id"]

        reads = []
        for _ in range(repeats):
            ids, page, calls = set(), 1, 0
            start = time.perf_counter()
            while True:
                result = call(op="page", page=page, revision=saved["revision"])
                calls += 1
                ids.update(row["capture"]["id"] for row in result["rows"])
                if not result["more"]:
                    break
                page = result.get("nextPage", page + 1)
            reads.append(time.perf_counter() - start)
            assert ids == {f"demo-{i}" for i in range(count)}
        process.stdin.close()
        assert process.wait(timeout=15) == 0
    print(f"Startup {startup * 1000:.1f} ms. {count} notes, {calls} IPC reads per scan, "
          f"median {statistics.median(reads) * 1000:.2f} ms over {repeats} scans.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--worker", type=Path, default=WORKER)
    parser.add_argument("--count", type=int, default=128)
    parser.add_argument("--repeats", type=int, default=15)
    args = parser.parse_args()
    if min(args.count, args.repeats) < 1:
        parser.error("Count and repeats must be positive.")
    with tempfile.TemporaryDirectory() as tmp:
        measure(args.worker.resolve(strict=True), tmp, args.count, args.repeats)
