"""PersonOS local scheduled read, manual renewal and explicit playback."""

from __future__ import annotations

import argparse
import json
import os
import sqlite3
import subprocess
import sys
import time
from collections import Counter
from contextlib import closing
from datetime import datetime
from pathlib import Path
from urllib.error import HTTPError

sys.path.insert(0, str(Path(__file__).resolve().parent))
import channels
import collect
import mcp
import project
import publish
import search

STATUS = mcp.STATE / "status.json"


def update(db, c):
    if not channels.scopes(db):
        return
    with db:
        collect.bind(db, c)
    collect.library(db, c)
    collect.memories(db, c)
    with db:
        collect.mark(db, "initial", int(time.time()))


def status(db, rows, c, *, cached=None):
    zone = mcp.source_zone(c.zone)
    expiry = getattr(c, "grant_expires_at", None)
    return dict(
        grant_expires=project.instant(expiry * 1000, zone) if expiry else None,
        checked=project.instant(int(time.time() * 1000), zone),
        history_before=collect.get(db, "history_before")
        if any(channels.can_collect(db, k) for k in ("event", "recording", "activities", "clips"))
        else None,
        tools=len(c.tools),
        grant_started=project.instant(c.grant["issued"] * 1000, zone),
        requests=c.calls,
        **(cached if cached is not None else inventory(db, rows)),
    )


def inventory(db, rows):
    blocked = [k for k in channels.FEATURES if channels.enabled(db, k) and not channels.can_collect(db, k)]
    return dict(
        disabled=sorted(channels.disabled(db)),
        states=dict(db.execute("SELECT state,count(*) FROM queue WHERE kind='transcript' GROUP BY state")),
        pending=db.execute("SELECT count(*) FROM queue WHERE kind='transcript' AND checked=0").fetchone()[0],
        unavailable=sorted(set(blocked + collect.get(db, "unavailable", []))),
        count=Counter(e["kind"] for e in rows),
        first=min((e["at"][:10] for e in rows), default=None),
        unclassified=sum(
            not item.get("scenes") for _, items, _ in project.cached(db, "activities") for item in items
        ),
        events_cut=sum(bool(r["meta"].get("truncated")) for r in rows),
    )


def render_state(db):
    # A quick validation of the last successful export. A file change takes the
    # regular path, including the complete external-edit check before publishing.
    library = publish.ROOT / "Sayver" / collect.get(db, "account") / "Kristal"
    files = [library / "kristal.db", library / "kristal.db-wal", mcp.STATE / "data.js", mcp.STATE / "texts"]
    stamps = []
    for path in files:
        try:
            info = path.lstat()
        except FileNotFoundError:
            stamps.append(None)
        else:
            stamps.append([info.st_ino, info.st_mtime_ns, info.st_size])
    return dict(
        files=stamps,
        timezone=collect.archive_zone(db).key,
        capabilities=channels.capabilities(db),
        disabled=sorted(channels.disabled(db)),
        unavailable=collect.get(db, "unavailable", []),
    )


def sync(db, c):
    from view import health, refresh

    update(db, c)
    cached = collect.get(db, "rendered")
    if cached and not collect.get(db, "dirty") and cached["state"] == render_state(db):
        result = status(db, None, c, cached=cached["inventory"])
        result["archive_changed"] = False
        health(result)
    else:
        with db:
            collect.mark(db, "rendered", None)
        rows = project.all_rows(db)
        current = inventory(db, rows)
        result = status(db, rows, c, cached=current)
        result["archive_changed"] = False if result["pending"] else publish.publish(db, rows)
        refresh(db, rows, result)
        if not result["pending"]:
            with db:
                collect.mark(db, "rendered", dict(state=render_state(db), inventory=current))
    mcp.atomic(STATUS, result)
    print(json.dumps(result, ensure_ascii=False))


def configure(db, values, *, grouped=False):
    from view import refresh

    choices = channels.group_choices if grouped else channels.choices
    valid = (channels.SECTIONS.keys() | channels.FEATURES.keys()) if grouped else channels.GROUPS
    changes = {}
    for pair in values:
        key, _, mode = pair.partition("=")
        if mode not in ("on", "off") or key in changes or key not in valid:
            raise mcp.Failure("invalid-option")
        changes[key] = mode == "on"
    if changes:
        if grouped:
            try:
                changes = channels.expand(db, changes)
            except ValueError as exc:
                raise mcp.Failure("invalid-option") from exc
        if not collect.get(db, "account"):
            with db:
                collect.mark(db, "disabled", sorted(channels.selection(db, changes)))
            print(json.dumps(choices(db), ensure_ascii=False))
            return
        if not STATUS.exists() or not collect.get(db, "initial"):
            raise mcp.Failure("initial-sync-required")
        last = json.loads(STATUS.read_text())
        with db:
            if channels.apply(db, changes):
                collect.mark(db, "rendered", None)
                rows = project.all_rows(db)
                changed = publish.publish(db, rows)
                last.update(archive_changed=changed, **inventory(db, rows))
                refresh(db, rows, last)
                mcp.atomic(STATUS, last)
                if last.get("error"):
                    report_error(last["error"])
    print(json.dumps(choices(db), ensure_ascii=False))


def authorize(db, host, previous, *, access=None):
    def revoked():
        with db:
            collect.mark(db, "mcp_capabilities", dict(tools=[], scopes=[], records=[], memory=[]))

    if access == "selected":
        requested = channels.scopes(db)
    elif access == "all" or not previous:
        requested = channels.ALL_SCOPES
    else:
        requested = previous["scopes"] or previous.get("registration", {}).get("scope", "").split()
    return mcp.login(host, requested, previous=previous, expected=collect.pinned(db), on_revoked=revoked)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(required=True, dest="command")
    search.arguments(commands)
    commands.add_parser("sync")
    commands.add_parser("status")
    commands.add_parser("settings")
    options = commands.add_parser("options")
    options.add_argument("--groups", action="store_true")
    options.add_argument("values", nargs="*")
    commands.add_parser("view")
    renew = commands.add_parser("renew")
    commands.add_parser("disconnect")
    login = commands.add_parser("login")
    login.add_argument("host")
    for cmd in (login, renew):
        cmd.add_argument(
            "--access", choices=("all", "selected"), help="请求全部读取权限，或仅请求本机选中的类别"
        )
    play = commands.add_parser("play")
    play.add_argument("recording")
    play.add_argument("--at-ms", type=int, required=True)
    args = parser.parse_args()
    if args.command == "settings":
        subprocess.run(["/usr/bin/open", mcp.STATE / "Sayver 同步设置.app"], check=True)
        return
    if args.command == "status":
        print(STATUS.read_text() if STATUS.exists() else "No completed check")
        return
    if args.command == "view":
        subprocess.run(["/usr/bin/open", mcp.STATE / "index.html"], check=True)
        return
    try:
        # Reading the last committed selection is safe even during a long background pass.
        store = mcp.STATE / "progress.sqlite3"
        if args.command == "options" and not args.values and store.is_file():
            with closing(sqlite3.connect(store.as_uri() + "?mode=ro", uri=True)) as db:
                configure(db, [], grouped=args.groups)
            return
        with mcp.exclusive("grant.lock"):
            if args.command == "search":
                search.run(store, args)
                return
            if args.command == "options":
                with closing(collect.open_store(store)) as db:
                    configure(db, args.values, grouped=args.groups)
                return
            if args.command in ("sync", "play"):
                with closing(collect.open_store(store)) as db:
                    if args.command == "play" and not channels.enabled(db, "audio"):
                        raise mcp.Failure("audio-disabled")
                    if not channels.scopes(db):
                        return
            if args.command == "sync" and STATUS.exists():
                prior = json.loads(STATUS.read_text())
                if prior.get("error") in {"disconnected", "grant-expired", "missing-token", "scope-mismatch"}:
                    raise mcp.Reauthorize(prior["error"])
            if args.command == "disconnect":
                mcp.vault("remove")
                report_error("disconnected")
                return
            candidate = None
            if args.command in ("login", "renew"):
                previous = mcp.vault("load") if args.command == "renew" else None
                host = previous["host"] if previous else args.host
                with closing(collect.open_store(store)) as db:
                    candidate = authorize(db, host, previous, access=args.access)
            c = candidate or mcp.Client()
            with closing(collect.open_store(store)) as db:
                if args.command == "play":
                    import playback

                    if collect.get(db, "grant") != collect.binding(c):
                        raise mcp.Failure("verify-account-first")
                    playback.play(db, c, args.recording, args.at_ms)
                else:
                    sync(db, c)
    except BlockingIOError:
        print("sync-in-progress")
        sys.exit(2)
    except Exception as exc:
        message = str(exc) if isinstance(exc, mcp.Failure) else type(exc).__name__
        if isinstance(exc, HTTPError):
            message = "http-" + str(exc.code)
        if args.command not in ("play", "options", "search"):
            report_error(message)
        if args.command == "search" and message in search.HINTS:
            message += " · " + search.HINTS[message]
        print(message, file=sys.stderr)
        sys.exit(1)


def report_error(reason):
    last = json.loads(STATUS.read_text()) if STATUS.exists() else {}
    last.update(error=reason, attempted_at=datetime.now().astimezone().isoformat(timespec="seconds"))
    mcp.atomic(STATUS, last)
    (mcp.STATE / "health.js").write_text("window.syncProblem=" + json.dumps(reason) + ";\n")


if __name__ == "__main__":
    main()
