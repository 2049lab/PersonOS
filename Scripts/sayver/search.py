"""Search explicit, authorized sources without adding results to the archive."""

from __future__ import annotations

import json
import sqlite3
from contextlib import closing
from datetime import date

import channels
import collect
import mcp
import playback
import project

SOURCES = {"events": "event", "transcripts": "transcript"}
MAX_PAGES = 8
COMMON = ("kind", "snippet", "recording_id", "started_at")
FIELDS = {
    "events": COMMON + ("event_id", "field"),
    "transcripts": COMMON + ("utterance_id", "start_ms", "end_ms", "transcript_version"),
}
HINTS = {
    "search-disabled": "在同步设置中开启对应的事件或转写。",
    "scope-search": "连接未提供所选内容的搜索权限，请检查同步设置。",
    "verify-account-first": "请先运行 personos-sayver sync 核对账号。",
    "initial-sync-required": "请先完成首次同步。",
    "invalid-search-query-or-limit": "关键词限 1 至 100 字，--limit 限 1 至 50。",
    "search-start-required": "请同时指定 --start，单日只传 --start。",
    "invalid-search-date": "日期请用 YYYY-MM-DD。",
    "invalid-search-range": "--end 不能早于 --start。",
    "invalid-search-cursor": "请沿用原查询条件，或去掉 --cursor 从头查。",
    "search-changed-restart-without-cursor": "资料已更新，请去掉 --cursor 重新查找。",
    "grant-expired": "请先运行 personos-sayver renew 续期。",
    "rate_limited": "搜索过于频繁，请稍后再试。",
}


def arguments(commands):
    cmd = commands.add_parser("search", help="查找已开启的事件和转写，不保存搜索结果")
    cmd.add_argument("query", help="1 至 100 字的连续关键词，忽略大小写")
    cmd.add_argument("--kind", choices=SOURCES, help="默认检索已开启且获准的两类文本")
    cmd.add_argument("--start", help="事件或录音的开始日期 YYYY-MM-DD，单独使用时只查一天")
    cmd.add_argument("--end", help="含结束日，须同时传 --start")
    cmd.add_argument("--limit", type=int, default=10, help="每页最多 1 至 50 条")
    cmd.add_argument("--cursor", help="沿用相同查询条件，传入上一页的 next_cursor")


def filters(args):
    query = args.query.strip()
    if not 1 <= len(query) <= 100 or not 1 <= args.limit <= 50:
        raise mcp.Failure("invalid-search-query-or-limit")
    params = dict(query=query, limit=args.limit)
    if args.cursor is not None:
        if not 1 <= len(args.cursor) <= 256:
            raise mcp.Failure("invalid-search-cursor")
        params["cursor"] = args.cursor
    if args.end and not args.start:
        raise mcp.Failure("search-start-required")
    for key in ("start", "end"):
        value = getattr(args, key)
        if value is not None:
            try:
                day = date.fromisoformat(value)
            except ValueError:
                raise mcp.Failure("invalid-search-date") from None
            if day.isoformat() != value or not 1970 <= day.year <= 9998:
                raise mcp.Failure("invalid-search-date")
            params[key] = value
    if args.end and args.end < args.start:
        raise mcp.Failure("invalid-search-range")
    return params


def _page(client, params):
    """An empty scan window is not an empty search. Bound interactive waiting."""
    seen = {params.get("cursor")}
    for _ in range(MAX_PAGES):
        page = client.call("search", **params)
        if page.get("status") == "invalid_cursor":
            raise mcp.Failure("invalid-search-cursor")
        if page.get("status") == "rate_limited":
            raise mcp.Failure("rate_limited")
        if page.get("status") in {"version_changed", "cursor_expired"}:
            raise mcp.Failure("search-changed-restart-without-cursor")
        if (
            page.get("timezone") != client.zone
            or not isinstance(page.get("items"), list)
            or len(page["items"]) > params["limit"]
            or "next_cursor" not in page
        ):
            raise mcp.Failure("invalid-search-response")
        cursor = page["next_cursor"]
        if cursor is None:
            break
        if not isinstance(cursor, str) or not 1 <= len(cursor) <= 256 or cursor in seen:
            raise mcp.Failure("invalid-search-cursor")
        if page["items"]:
            break
        seen.add(cursor)
        params["cursor"] = cursor
    return page


def _locator(hit, kinds, client):
    if not isinstance(hit, dict) or not isinstance(hit.get("kind"), str):
        raise mcp.Failure("invalid-search-hit")
    kind = hit.get("kind")
    rid = hit.get("recording_id")
    when = hit.get("started_at")
    if (
        kind not in kinds
        or not isinstance(rid, str)
        or not rid
        or type(when) is not int
        or not 0 <= when < 253370764800000
        or not isinstance(hit.get("snippet"), str)
    ):
        raise mcp.Failure("invalid-search-hit")
    if kind == "events":
        event = hit.get("event_id")
        if (
            not isinstance(event, str)
            or not event
            or hit.get("field") not in ("title", "summary", "short_summary")
        ):
            raise mcp.Failure("invalid-search-event")
        args = dict(kind="events", event_id=event)
        if "activity:read" in client.scopes:
            args["include_scenes"] = False
        return dict(name="read_records", arguments=args)
    start, end, version = (hit.get(k) for k in ("start_ms", "end_ms", "transcript_version"))
    if (
        not all(type(n) is int for n in (start, end, version))
        or not 0 <= start < end
        or not isinstance(hit.get("utterance_id"), str)
    ):
        raise mcp.Failure("invalid-search-transcript")
    return dict(
        name="read_transcript",
        arguments=dict(recording_id=rid, start_ms=start, end_ms=end, expected_version=version),
    )


def _links(db, client, items):
    if not items:
        return
    keys = {item.get("event_id") or item["recording_id"] for item in items}
    marks = ",".join("?" for _ in keys)
    found = {
        (kind, key): version
        for kind, key, version in db.execute(
            f"SELECT kind,key,CASE WHEN kind='transcript' THEN json_extract(body,'$.version') END FROM cache "
            f"WHERE kind IN ('event','recording','transcript') AND key IN ({marks})",
            tuple(keys),
        )
    }
    index = mcp.STATE / "index.html"
    audio = channels.enabled(db, "audio") and "audio:read" in client.scopes and "play_audio" in client.tools
    for item in items:
        if item["kind"] == "events":
            eid = item["event_id"]
            if ("event", eid) not in found:
                continue
            fragment = project.digest("event/" + eid)[:24]
        else:
            rid = item["recording_id"]
            if ("recording", rid) not in found or found.get(("transcript", rid)) != item[
                "transcript_version"
            ]:
                continue
            start = item["start_ms"]
            fragment = project.digest("recording/" + rid)[:24] + "@" + str(start)
            if audio:
                item["play"] = (
                    f"~/.local/bin/personos-sayver play {playback.recording_key(rid)} --at-ms {start}"
                )
        if index.is_file():
            item["local_url"] = index.as_uri() + "#" + fragment


def run(store, args):
    params = filters(args)
    if not store.is_file():
        raise mcp.Failure("initial-sync-required")
    with closing(sqlite3.connect(store.as_uri() + "?mode=ro", uri=True)) as db:
        selected = {k for k, feature in SOURCES.items() if channels.enabled(db, feature)}
        if args.kind:
            selected &= {args.kind}
        if not selected:
            raise mcp.Failure("search-disabled")
        client = mcp.Client()
        if collect.get(db, "grant") != collect.binding(client):
            raise mcp.Failure("verify-account-first")
        kinds = {k for k in selected if channels.FEATURES[SOURCES[k]][0] in client.scopes}
        if not kinds or "search" not in client.tools:
            raise mcp.Failure("scope-search")
        if len(kinds) == 1:
            params["kind"] = next(iter(kinds))
        zone = mcp.source_zone(client.zone)
        result = _page(client, params)
        items = []
        for hit in result["items"]:
            read = _locator(hit, kinds, client)
            public = {key: hit[key] for key in FIELDS[hit["kind"]]}
            items.append(dict(public, at=project.instant(hit["started_at"], zone), read=read))
        _links(db, client, items)
        print(
            json.dumps(
                dict(items=items, timezone=client.zone, next_cursor=result["next_cursor"]), ensure_ascii=False
            )
        )
