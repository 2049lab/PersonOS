"""Exercise a relocated PersonOS.app without a development home, pip or network."""
import json
import os
import mmap
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile

contents = Path(sys.argv[1]).resolve(strict=True) / "Contents"
resources = contents / "Resources"
scripts = resources / "Kristal"


def worker(name, args, request):
    binary = resources / "Runtime" / "Archive" / "bin/python3.11"
    result = subprocess.run(
        [binary, "-IB", scripts / name, *args], cwd=scripts, env=env, check=True, timeout=90,
        text=True, input=json.dumps(request) + "\n", stdout=subprocess.PIPE,
    )
    return json.loads(result.stdout)


def check_session_worker(home, archive):
    """Keep the parent pipe open exactly as the unlocked app does."""
    script = resources / "SessionMemory/Scripts/session_memory/managed.py"
    assert script.is_file() and not list(script.parent.glob("route.json"))
    support = home / "Session smoke"
    support.mkdir(mode=0o700)
    policy = sqlite3.connect(support / "PersonOS.sqlite3")
    try:
        policy.executescript("""
            create table policy(key text primary key,value text not null);
            create table audit(stamp real,channel text,action text,item text);
        """)
        message = "周六我想拍一组灯塔照片。"
        capture = dict(id="session-smoke", kind="conversation", source="Codex", title="海岸",
                       url="", text="我\n" + message, turns=[dict(text=message, role="user", at=1780201012)],
                       created=1780201012, occurred=1780201012, updated=1780201012,
                       tags=[], note="", anchor="", html="", attachment="")
        stored = worker("archive.py", [archive], dict(op="put", capture=capture, channel="agents"))
        assert stored["rows"][0]["subtype"] == "agent.session"
        python = resources / "Runtime/Archive/bin/python3.11"
        with subprocess.Popen(
            ["/usr/bin/sandbox-exec", "-p", "(version 1) (allow default) (deny network*)", python, "-IB", script],
            cwd=script.parent, env=dict(env, HOME=str(support)), text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        ) as process:
            process.stdin.write(json.dumps(dict(action="index", support=str(support), archive=str(archive))) + "\n")
            process.stdin.flush()
            try:
                assert process.wait(timeout=90) == 0
            except subprocess.TimeoutExpired:
                process.kill()
                raise
            report = json.load(process.stdout)
        assert report["state"] == "current" and report["l1_sessions"] == 1, report
        assert report["l2_sessions"] == 0 and not report["external_enabled"]
        assert policy.execute("select count(*) from audit").fetchone()[0] == 0
        worker("archive.py", [archive], dict(op="remove", id=capture["id"], channel="agents"))
    finally:
        policy.close()
    print("PASS  Offline bundled session worker, local statistics and no external grant")


def check_javascript(home, env):
    # Exercise both embedded engines after signing, without starting an agent.
    sandbox = "(version 1) (allow default) (deny network*)"
    isolated = dict(
        env, TMPDIR=home, XDG_CONFIG_HOME=home / "config", XDG_CACHE_HOME=home / "cache",
        XDG_DATA_HOME=home / "data", XDG_STATE_HOME=home / "state",
        OPENCODE_DISABLE_AUTOUPDATE="1", OPENCODE_DISABLE_MODELS_FETCH="1",
        OPENCODE_DISABLE_PROJECT_CONFIG="1", OPENCODE_DISABLE_CLAUDE_CODE="1",
        OPENCODE_DISABLE_DEFAULT_PLUGINS="1", OPENCODE_DISABLE_FILEWATCHER="1",
    )

    def run(helper, *args):
        return subprocess.check_output(
            ["/usr/bin/sandbox-exec", "-p", sandbox, contents / "Helpers" / helper, *args],
            cwd=home, env=isolated, stdin=subprocess.DEVNULL, text=True, timeout=20,
        ).strip()

    assert run("pico-node", "-p", "[1,2,3].map(x => x*x).join(',')") == "1,4,9"
    version = run("opencode", "--version")
    assert re.fullmatch(r"\d+\.\d+\.\d+(?:[-+][\w.+-]+)?", version), version
    print(f"PASS  Offline JavaScript and OpenCode {version}")


def check_bundle():
    assert {p.name for p in (resources / "Runtime").iterdir()} == {"Archive"}
    assert (scripts / "timem_kristal/production.py").is_file()
    assert (scripts / "TiMem-LICENSE").is_file()
    markers = [os.fsencode(str(Path.home()) + "/"), os.fsencode(tempfile.gettempdir() + "/")]
    for path in contents.rglob("*"):
        if path.is_symlink():
            assert path.resolve().is_relative_to(contents), path
        if not path.is_file():
            continue
        assert path.suffix not in {".db", ".sqlite", ".sqlite3", ".p8", ".p12", ".provisionprofile", ".jsonl"}, path
        assert path.name not in {".env", ".DS_Store", "direct_url.json", "models.json"}, path
        if path.stat().st_size:
            with path.open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as data:
                if any(data.find(marker) >= 0 for marker in markers):
                    raise ValueError(f"Build machine path in {path.relative_to(contents)}")
    for name in ("manifest.json", "panel.js", "worker.js", "native.mjs"):
        assert (resources / "Browser" / name).is_file(), name
    notices = (resources / "AgentsView-Notices.txt").read_text(encoding="utf-8")
    for marker in ("AgentsView reader (upstream ", "=== Go ", "@v"):
        assert marker in notices, f"Incomplete Go notices, missing {marker}"
    print("PASS  Bundle paths, development metadata, browser resources and Go notices")


check_bundle()
with tempfile.TemporaryDirectory(prefix="PersonOS test ") as tmp:
    home = Path(tmp)
    env = dict(HOME=tmp, CFFIXED_USER_HOME=tmp, PERSONOS_HOME=tmp, LANG="en_US.UTF-8", PATH="/usr/bin:/bin")
    check_javascript(home, env)
    archive = home / ".kristal"
    note = dict(id="preview", kind="journal", url="", title="旅行", text="周六去看海。",
                source="Notes", created=1780201012.7, updated=1780201013.2, attachment="",
                tags=["sample"], note="", html="", anchor="")
    assert worker("archive.py", [archive], dict(op="page"))["rows"] == []
    worker("archive.py", [archive], dict(op="put", capture=note, channel="manual"))
    saved = worker("archive.py", [archive], dict(op="page"))["rows"]
    assert len(saved) == 1 and saved[0]["capture"]["text"] == note["text"]
    assert worker("bridge.py", [home / "Kristal"], dict(action="cards"))["count"] == 0
    result = worker("stories.py", [home, archive, home / "Media", contents / "Helpers/PersonOSVision"],
                    dict(action="sync", mode=0, query="", offset=0))
    assert result["status"] == "ready", result
    worker("archive.py", [archive], dict(op="remove", id="preview", channel="manual"))
    assert not worker("archive.py", [archive], dict(op="page"))["rows"]
    assert not (home / "Library/Application Support/PersonOS/Runtime").exists()
    print("PASS  Offline archive write, reopen, knowledge, TiMem sync and deletion")
    check_session_worker(home, archive)

    python = resources / "Runtime/Archive/bin/python3.11"
    subprocess.run([python, "-IB", Path(__file__).with_name("archive_host.py"), contents],
                   check=True, env=env, timeout=100)
    apps = json.loads((resources / "CloudApps/catalog.json").read_text())
    assert apps and not any(".invalid" in row.get("direct", "") or row["slug"] == "sayver" for row in apps)
    assert not (scripts / "models.js").read_text().strip()
    print("PASS  Public connector catalog and optional integrations")
