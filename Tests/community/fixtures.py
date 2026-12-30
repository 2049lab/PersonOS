"""Compare the installed worker's snapshots with the reviewed fixture pair."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

LIMIT = 8 * 1024 * 1024


def require(condition, message):
    if not condition:
        raise ValueError(message)


def copy_input(source, target):
    require(source.resolve() == source and source.is_file() and source.stat().st_nlink == 1
            and source.stat().st_size <= LIMIT, f"Use an unlinked synthetic {source.name} up to 8 MiB")
    shutil.copyfile(source, target)


def fixture_rows(cli, path):
    cli("fixture", path)
    rows = json.loads(path.read_bytes())
    require(isinstance(rows, list), f"Use a JSON array in {path.name}")
    return rows


def run_cases(cli, env, stage, worker, fixture, slug):
    fixtures = stage / "home/fixtures"
    fixtures.mkdir()
    account = hashlib.sha256(b"default").hexdigest()

    def run(stem, *, invalid=False):
        selected = fixtures / (stem + ".json")
        copy_input(fixture / selected.name, selected)
        output = stage / stem
        output.mkdir()
        request = dict(input=str(selected), output=str(output), id=slug, account=account)
        result = subprocess.run([sys.executable, "-IB", worker], input=json.dumps(request).encode(), cwd=output,
                                env=env, timeout=30, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        files = sorted(p for p in output.glob("*.posfeed") if not p.name.startswith("."))
        require((result.returncode != 0) == invalid, f"Unexpected worker status for {selected.name}")
        if invalid or stem == "empty":
            require(not files, f"{selected.name} must not publish records")
            return []
        require(len(files) == 1, "Use small fixtures producing a single file for the Hub fixture runner")
        return fixture_rows(cli, files[0])

    expected = []
    for stem, result in (("input", "expected"), ("updated", "updated")):
        name = result + ".posfeed"
        rows = fixture_rows(cli, fixture / name)
        require(all(row["account"] == "demo" for row in rows), "Use demo as the fixture account")
        scoped = [dict(row, account=account) for row in rows]
        require(run(stem) == scoped, f"Installed worker differs from {name} with an opaque account")
        expected.append({(r["source"], r["account"], r["id"]): r for r in scoped})
        (fixtures / name).write_text(json.dumps(scoped, ensure_ascii=False), encoding="utf-8")

    first, edit = expected
    shared = first.keys() & edit.keys()
    changed = sum(first[key] != edit[key] for key in shared)
    require(changed, "Edit at least one row while preserving its source, account and ID")
    for stem in ("invalid", "empty"):
        if (fixture / (stem + ".json")).exists():
            run(stem, invalid=stem == "invalid")
            print(f"PASS  {stem}.json produced no partial output")
    print(f"PASS  Snapshot comparison · initial {len(first)}, added {len(edit)-len(shared)}, "
          f"changed {changed}, same {len(shared)-changed}, absent {len(first)-len(shared)}", flush=True)
