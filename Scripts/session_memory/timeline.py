"""Materialize private timeline rows for the offline reader on the owner Mac."""

from __future__ import annotations

import json
import os
import re
import tempfile
from datetime import datetime

import local_inputs
import story_sources
from reading import SENSITIVE, digest, encode, messages

SCHEMA = 2  # Every citation keeps the UTC offset at its instant, including repeated local hours.
RISK = re.compile(
    r"身份证|住址|收货|微信号|车牌|家庭地址|门牌|卡号|联系方式|开户|发票|薪资|工资|病历|诊断|"
    r"credential|secret|private.key|\d{6,}|(?:\d[ \-()]){5}|[<>@]|"
    r"(?:^|\s)(?:ssh|curl)\s|^\s*(?:Message Type|##? Context from my IDE)",
    re.IGNORECASE,
)


def excerpt(text, limit):
    if (
        not text
        or len(text) > 1100
        or SENSITIVE.search(text)
        or RISK.search(text)
        or "```" in text
    ):
        return ""
    value = " ".join(text.split())
    return value if len(value) <= limit else value[: limit - 1] + "…"


def inputs(item):
    # Keep original conversation ordinals for linking the historical review.
    positions = {}
    for i, msg in enumerate(local_inputs.stats.visible_messages(item), 1):
        positions.setdefault(msg.get("id"), "U" + str(i))
    return [
        [
            clock.isoformat(sep=" ", timespec="seconds"),
            positions[key],
            excerpt(story_sources._owner_message(row, None, True), 66),
        ]
        for _, key, row, _, clock in messages(item)
        if row["role"] == "user"
    ]


def missing(db):
    return dict(
        db.execute(
            """
        select s.item,s.version from sessions s left join timeline_inputs t
        on s.id=t.id and s.version=t.version and t.schema_version=?
        where t.id is null""",
            (SCHEMA,),
        )
    )


def capture(db, obj):
    db.execute(
        "insert or replace into timeline_inputs values(?,?,?,?)",
        (obj["metadata"]["id"], obj["version"], SCHEMA, encode(inputs(obj))),
    )


def reviewed_terms(db):
    for name, data in db.execute(
        "select source,data from features where source!='ai_all'"
    ):
        for word, record in json.loads(data)["words"].items():
            if (record.get("review") or {}).get("label") != "保留":
                continue
            if re.fullmatch(r"[\u4e00-\u9fffA-Za-z0-9_+.#-]{2,32}", word) and excerpt(
                word, 32
            ):
                yield [name, word, record["byDay"]]


def project(row, turns):
    card = dict(
        id=row["id"], agent=row["agent"], stream="AI", date=row["date"], turns=turns
    )
    if row["mode"] in ("reviewed_snapshot", "maas"):
        for field in (
            "title",
            "summary",
            "claims",
            "signals",
            "summary_refs",
            "count",
            "parts",
            "version",
            "note",
        ):
            if field in row:
                card[field] = row[field]
        card["evidence"] = {
            ref: excerpt(text, 420) or "此处仅保留引用位置。"
            for ref, text in row["evidence"].items()
        }
        card["times"] = {
            ref: datetime.fromisoformat(c["at"])
            .astimezone()
            .isoformat(sep=" ", timespec="seconds")
            for ref, c in row["citations"].items()
        }
    return card


def publish(db, path, generation, items, lookup, current):
    """Only expose fully validated summaries. An unfinished session still has L1."""
    expected = missing(db)
    with db:
        for obj in items:
            if expected.get(obj["item_id"]) == obj["version"]:
                capture(db, obj)
    if missing(db):
        return
    rows = db.execute("select id,data from timeline_inputs order by id")
    sessions = [project(lookup(db, key), json.loads(data)) for key, data in rows]
    if len({s["id"] for s in sessions}) != len(sessions):
        raise ValueError("Ambiguous timeline IDs")
    payload = dict(
        sessions=sessions,
        terms=list(reviewed_terms(db)),
        updated=datetime.now().astimezone().isoformat(sep=" ", timespec="seconds"),
    )
    write(path, generation, payload, current)


def write(path, generation, payload, current, *, variable="personosSessions"):
    data = (
        encode(payload)
        .replace("<", r"\u003c")
        .replace("\u2028", r"\u2028")
        .replace("\u2029", r"\u2029")
    )
    fd, temp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write(f"// {generation}\nwindow.{variable}={data};\n")
        if current():
            os.replace(temp, path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def stamp(db, snapshot):
    return digest(
        [
            SCHEMA,
            snapshot,
            list(
                db.execute(
                    "select id,fingerprint,answer is not null from parts order by id,fingerprint"
                )
            ),
            list(db.execute("select source,stamp from features order by source")),
        ]
    )


def fresh(path, generation):
    if not path.is_file() or path.is_symlink() or path.stat().st_mode & 0o077:
        return False
    with path.open() as stream:
        return stream.readline(128) == f"// {generation}\n"
