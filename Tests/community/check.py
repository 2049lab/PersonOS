"""Check one independent selected-file collector without opening the app or using a network."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
HUB = ROOT / "Hub"
CLI = HUB / "scripts/connector.py"
PYTHON = [sys.executable, "-IB"]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def prepare(stage):
    home, tmp = stage / "home", stage / "tmp"
    resources = stage / "Resources/Kristal"
    for folder in (home, tmp, resources):
        folder.mkdir(parents=True)
    for source, name in [(ROOT / "Mac/Kristal/hub.py", "hub.py"), (HUB / "scripts/catalog.py", "hub_catalog.py"),
                         (HUB / "index.json", "hub-index.json"), (ROOT / "Mac/Kristal/archive.py", "archive.py")]:
        shutil.copyfile(source, resources / name)
    return dict(HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(tmp) + "/",
                PERSONOS_HOME=str(stage / "library"), PATH=os.defpath, LANG="en_US.UTF-8")


def check(args, stage):
    env = prepare(stage)
    store = stage / "library/Hub"
    slug = args.id
    source = Path(os.path.abspath(args.hub))

    def cli(*arguments):
        return subprocess.check_output([*PYTHON, CLI, *arguments], cwd=stage, env=env, timeout=90, text=True).strip()

    def market(op, *, rejected=False, **kwargs):
        raw = subprocess.check_output([*PYTHON, stage / "Resources/Kristal/hub.py", store], cwd=stage,
                                      env=env, input=json.dumps(dict(op=op, **kwargs)).encode(), timeout=30)
        result = json.loads(raw)
        require(bool(result["issue"]) == rejected, f"{op} failed expectation. {result['issue']}")
        return result

    def entry(reply):
        matches = [item for item in reply["entries"] if item["package"]["id"] == slug
                   and item["source"]["address"] == str(source.resolve())]
        require(len(matches) == 1, "Expected one independent listing for this ID")
        return matches[0]

    cli("check", source)
    item = entry(market("add", address=str(source)))
    require(item["canInstall"] and not item["installed"] and not item["listing"], item["reason"])
    package, preview = item["package"], item["disclosure"]
    require(preview, "Add disclosure.json to the collector and run connector.py update")
    require(set(package["permissions"]) == {"local-client", "selected-files"}
            and package["runtime"]["type"] == "python-worker-v1"
            and not any(Path(path).name in {"directory_scope.py", "repository_scope.py"}
                        for path in package["runtime"]["files"]), "Expected a selected-file worker")
    archive = cli("pack", source, slug, "--output", stage / "dist")
    local = market("preview", path=archive)["preview"]
    require(local["digest"] == item["digest"] and local["isLocal"] and local["canInstall"],
            "ZIP and directory disagree")
    print(package["name"], package["version"], "·", ", ".join(package["permissions"]))
    for key in ("reads", "saves", "example"):
        print(f"  {key:8} {preview[key]}")
    print("  digest  ", item["digest"], sep="")
    print("PASS  Mac package preview matches the directory. Custom disclosure comes from index.json.", flush=True)
    require(not (store / "installed").exists() and not (store / "grants").exists(),
            "Preview unexpectedly installed or granted access")
    if not args.trust_worker:
        print("Stopped before installation or execution. Review the worker before using --trust-worker.")
        return

    fixture = source / "fixtures" / slug
    for name in ("expected.posfeed", "updated.posfeed"):
        cli("fixture", fixture / name)
    cli("test", source, slug, "--trust-worker")
    confirmation = dict(id=item["id"], digest=item["digest"])
    market("install", id=item["id"], digest="0" * 64, rejected=True)
    installed = entry(market("install", **confirmation))
    grants = store / "grants"
    require(installed["installed"] and installed["installedDigest"] == item["digest"]
            and installed["installedDisclosure"] == preview and not any(grants.glob("*")),
            "Installation must preserve the reviewed disclosure without granting access")
    worker = store / "packages" / slug / item["digest"] / "collect.py"
    fixtures = stage / "home/fixtures"
    fixtures.mkdir()
    expected = []
    account = hashlib.sha256(b"default").hexdigest()
    for stem, result in (("input", "expected"), ("updated", "updated")):
        path = fixture / (stem + ".json")
        require(path.resolve() == path and path.is_file() and path.stat().st_nlink == 1
                and path.stat().st_size <= 8 * 1024 * 1024, "Use ordinary, unlinked synthetic inputs up to 8 MiB")
        selected = fixtures / path.name
        shutil.copyfile(path, selected)
        output = stage / stem
        output.mkdir()
        request = dict(input=str(selected), output=str(output), id=slug, account=account)
        subprocess.run([*PYTHON, worker], input=json.dumps(request).encode(), cwd=output, env=env, timeout=30,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
        files = [p for p in output.glob("*.posfeed") if not p.name.startswith(".")]
        require(len(files) == 1 and not files[0].is_symlink() and files[0].is_file()
                and files[0].stat().st_nlink == 1, "Expected one regular snapshot")
        cli("fixture", files[0])
        rows = json.loads((fixture / (result + ".posfeed")).read_bytes())
        require(isinstance(rows, list) and len(rows) == 1 and rows[0]["account"] == "demo",
                "Use one expected demo record for each input")
        row = dict(rows[0], account=account)
        require(json.loads(files[0].read_bytes()) == [row], f"Installed worker differs from {result}.posfeed")
        expected.append(row)
        (fixtures / (result + ".posfeed")).write_text(json.dumps([row]))
    require(expected[0] != expected[1] and all(expected[0][k] == expected[1][k] for k in ("source", "account", "id")),
            "The edit must change content while preserving the source, account and ID")
    print("PASS  Install, replay fixture, opaque account and edited snapshot with stable identity", flush=True)

    def native(*arguments):
        subprocess.run([stage / "check", *arguments], input=json.dumps(installed).encode(),
                       env=env, cwd=stage, check=True, timeout=120)

    if args.archive_runtime:
        runtime = stage / "Resources/Runtime"
        runtime.mkdir()
        (runtime / "Archive").symlink_to(args.archive_runtime.resolve(), target_is_directory=True)
        result = subprocess.run([runtime / "Archive/bin/python3.11", "-IB", "-c",
                                 "from importlib.metadata import version; print(version('kristal'))"],
                                cwd=stage, env=env, capture_output=True, timeout=15)
        require(result.returncode == 0 and result.stdout.strip() == b"0.2.3",
                "The Archive runtime must include kristal==0.2.3")
        print("Building the isolated Mac import check (Swift, two jobs)…", flush=True)
        subprocess.run(["bash", HERE / "build.sh", stage], check=True, timeout=300)
        native()
        require(len(list(grants.glob("*.json"))) == 1, "Missing reconnected grant before uninstall")
    removed = entry(market("remove", **confirmation))
    require(not removed["installed"] and not (store / "packages" / slug).exists()
            and not (store / "installed" / (slug + ".json")).exists() and not any(grants.glob("*")),
            "Uninstall left a receipt, grant or payload behind")
    print("PASS  Removed local package and receipt", flush=True)
    if args.archive_runtime:
        native("removed")
    else:
        print("Snapshot checks only. Use --archive-runtime on macOS to test persistence and revocation.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hub", type=Path, default=ROOT / "examples/taskwarrior", help="local Hub directory")
    parser.add_argument("--id", default="taskwarrior-done", help="collector ID")
    parser.add_argument("--trust-worker", action="store_true", help="execute reviewed code with your user permissions")
    parser.add_argument("--archive-runtime", type=Path, help="Mac Archive runtime with bin/python3.11 and Kristal 0.2.3")
    args = parser.parse_args()
    if sys.version_info < (3, 11) or not CLI.is_file():
        parser.error("Use Python 3.11+ and a checkout containing the pinned Hub submodule")
    if args.archive_runtime and (not args.trust_worker or sys.platform != "darwin"
                                 or not os.access(args.archive_runtime / "bin/python3.11", os.X_OK)):
        parser.error("Use --trust-worker on macOS and supply an existing Archive runtime directory")
    with tempfile.TemporaryDirectory(prefix="community-") as folder:
        stage = Path(folder).resolve()
        check(args, stage)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        sys.exit(str(exc))
