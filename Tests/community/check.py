"""Check one independent selected-file collector without opening the app or using a network."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZipFile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
HUB = ROOT / "Hub"
CLI = HUB / "scripts/connector.py"
PYTHON = [sys.executable, "-IB"]

sys.path.insert(0, str(HERE))
from fixtures import require, run_cases


def next_zip(stage, package, preview, archive, cli):
    # Build a synthetic patch release from the reviewed bytes without touching
    # the author's directory. No network refresh or extra permissions.
    slug = package["id"]
    major, minor, patch = package["version"].split(".")
    root = stage / "upgrade"
    target = root / "connectors" / slug
    target.mkdir(parents=True)
    updated = dict(package, version=f"{major}.{minor}.{int(patch) + 1}")
    (target / "connector.json").write_text(json.dumps(updated))
    (target / "disclosure.json").write_text(json.dumps(preview))
    with ZipFile(archive) as source:
        for relative in package["runtime"]["files"]:
            path = root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(source.read(relative))
    cli("update", root)
    return cli("pack", root, slug)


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
    store = stage / "review/Hub"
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
                   and item["source"]["address"] == str(source)]
        require(len(matches) == 1, "Expected one independent listing for this ID")
        return matches[0]

    cli("check", source)
    # Hub has rejected linked roots, allowing the OS-owned /tmp and /var
    # aliases on macOS. Use that physical root for strict per-file checks.
    source = source.resolve(strict=True)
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
    run_cases(cli, env, stage, worker, fixture, slug)
    removed = entry(market("remove", **confirmation))
    require(not removed["installed"] and not (store / "packages" / slug).exists()
            and not (store / "installed" / (slug + ".json")).exists() and not any(grants.glob("*")),
            "Uninstall left a receipt, grant or payload behind")

    # Exercise the actual local ZIP update channel, including a swapped file
    # after preview. The independent directory cannot replace an installed ZIP.
    upgrade = str(args.upgrade_zip.absolute()) if args.upgrade_zip else next_zip(stage, package, preview, archive, cli)
    local_id = local["id"]
    candidate = market("preview", path=upgrade)["preview"]
    require(candidate["id"] == local_id and candidate["digest"] != local["digest"],
            "Choose a different ZIP with the same collector ID and a higher version")
    market("install", id=local_id, digest=local["digest"], path=upgrade, rejected=True)
    market("install", id=local_id, digest=local["digest"], path=archive)
    installed_zip = store / "packages" / slug / local["digest"]
    market("install", **confirmation, rejected=True)
    newer = market("preview", path=upgrade)["preview"]
    require(newer["digest"] == candidate["digest"] and newer["id"] == local_id
            and newer["isLocal"] and newer["updateAvailable"]
            and newer["installedDigest"] == local["digest"] and not newer["disclosure"]
            and newer["package"]["runtime"]["type"] == "python-worker-v1"
            and set(newer["package"]["permissions"]) == set(package["permissions"]),
            "Expected a newer selected-file ZIP for the same collector without new permissions")
    market("install", id=local_id, digest=newer["digest"], path=upgrade)
    market("preview", path=archive, rejected=True)
    require(not installed_zip.exists() and not any(grants.glob("*")), "Old package or grant survived update")
    market("remove", id=local_id, digest=newer["digest"])
    print(f"PASS  ZIP reinstall and {package['version']} → {newer['package']['version']}, "
          "stale confirmation, source switch and downgrade rejected", flush=True)
    if not args.archive_runtime:
        print("Snapshot checks only. Use --archive-runtime on macOS to test persistence and revocation.")
        return

    plan = dict(slug=slug, source=str(source), digest=item["digest"], disclosure=preview,
                upgradeDigest=newer["digest"], waitForPoll=args.wait_for_poll)
    shutil.copyfile(archive, stage / "current.zip")
    shutil.copyfile(upgrade, stage / "upgrade.zip")
    run_mac(stage, args.archive_runtime, env, plan)
    if args.screenshots:
        args.screenshots.mkdir(mode=0o700)
        for name in ("directory", "preview", "connected", "zip", "update"):
            file = stage / (name + ".png")
            require(file.is_file() and not file.is_symlink(), "Expected a rendered sheet")
            with (args.screenshots / file.name).open("xb") as out:
                out.write(file.read_bytes())
        print("Mac previews saved to", args.screenshots)


def run_mac(stage, archive_runtime, env, plan):
    runtime = stage / "Resources/Runtime"
    runtime.mkdir()
    (runtime / "Archive").symlink_to(archive_runtime.resolve(), target_is_directory=True)
    result = subprocess.run([runtime / "Archive/bin/python3.11", "-IB", "-c",
                             "from importlib.metadata import version; print(version('kristal'))"],
                            cwd=stage, env=env, capture_output=True, timeout=15)
    require(result.returncode == 0 and result.stdout.strip() == b"0.2.3",
            "The Archive runtime must include kristal==0.2.3")
    print("Building the isolated Mac import check (Swift, two jobs)…", flush=True)
    subprocess.run(["bash", HERE / "build.sh", stage], check=True, timeout=300)
    for phase in ("import", "restart"):
        subprocess.run([stage / "check", phase], input=json.dumps(plan).encode(),
                       env=env, cwd=stage, check=True, timeout=240)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hub", type=Path, default=ROOT / "examples/taskwarrior", help="local Hub directory")
    parser.add_argument("--id", default="taskwarrior-done", help="collector ID")
    parser.add_argument("--trust-worker", action="store_true",
                        help="run the reviewed worker and any upgrade with your local user permissions")
    parser.add_argument("--archive-runtime", type=Path, help="Mac Archive runtime with bin/python3.11 and Kristal 0.2.3")
    parser.add_argument("--upgrade-zip", type=Path, help="test a reviewed higher version, executed on Mac after reauthorization")
    parser.add_argument("--wait-for-poll", action="store_true", help="wait one minute for the Mac scheduler to import edits")
    parser.add_argument("--screenshots", type=Path, metavar="NEW_DIR",
                        help="save the offscreen Mac review and connection previews to a new directory")
    args = parser.parse_args()
    if args.screenshots and (not args.archive_runtime or args.screenshots.exists()
                             or not args.screenshots.parent.is_dir()):
        parser.error("--screenshots requires --archive-runtime and a new directory under an existing parent")
    if args.wait_for_poll and not args.archive_runtime:
        parser.error("--wait-for-poll requires --archive-runtime")
    if args.upgrade_zip and not args.trust_worker:
        parser.error("--upgrade-zip requires --trust-worker")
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
