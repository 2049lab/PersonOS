"""Materialize private timeline rows for the offline reader on the owner Mac."""

from __future__ import annotations

import json
import os
import re
import tempfile
import unicodedata
from collections import Counter
from datetime import datetime

import local_inputs
import story_sources
from reading import SENSITIVE, ZONE, digest, encode, messages

# L3 fingerprints include the exact JSON of each timeline row. An upgrade must
# never make unchanged history missing or put it back in the model queue.
SCHEMA = 1
SNIPPET_LIMIT = 66
EXCERPT_LIMIT = 1100
OWNER_LIMIT = 4200
RISK = re.compile(
    r"身份证|住址|收货|微信号|车牌|家庭地址|门牌|卡号|联系方式|开户|发票|薪资|工资|病历|诊断|"
    r"credential|secret|private.key|\d{6,}|(?:\d[ \-()]){5}|[<>@]|"
    r"(?:^|\s)(?:ssh|curl)\s|^\s*(?:Message Type|##? Context from my IDE)",
    re.IGNORECASE,
)
MACHINE = re.compile(
    r"^\s*(?:automation\b|heartbeat\b|message type\b|#|>|(?:role|user|assistant|system|developer)\s*:|"
    r"请扮演|你是(?:一名|一个)|你负责|以下是引用|引用[:：]|转发|子任务|任务编号|身份[:：])",
    re.IGNORECASE | re.MULTILINE,
)
IDENTITY = re.compile(
    r"姓名|名字(?:叫|是|:)|我(?:姓|叫|名叫)|我是(?!否|想|希望|准备|打算|计划)|实名|昵称|"
    r"证件|护照|工号|学号|身份证|出生日期|联系(?:我|人|信息)|电话|手机号码?|地址|住址|"
    r"住在|用户(?:名|\s*id)|账号|账户|微信号|\bi(?: am|['’]m)\s+(?-i:[A-Z])|"
    r"\b(?:my name|i am called|username|real name|phone|contact|passport|address|ssn|user[ _-]?id)\b",
    re.IGNORECASE,
)
PATH = re.compile(r"[/\\]|www\.|\.[a-z]{2,}", re.IGNORECASE)
CODE = re.compile(
    r"[`{}\[\]$=|~]|[a-z0-9_]\s*\(|[a-z0-9]_[a-z0-9]|"
    r"(?:^|[^a-z])(?:git|curl|ssh|sudo|wget|bash|zsh|pip|npm|python3?|rm|mv|chmod|cat|echo|import|def|function|"
    r"const|var|let|class|select|insert into|delete from)\s",
    re.IGNORECASE,
)
REASONS = ("authorship", "machine", "too_long", "identity", "path", "sensitive", "code")


def _rejection(text):
    if not text:
        return "authorship"
    if len(text) > EXCERPT_LIMIT:
        return "too_long"
    normalized = unicodedata.normalize("NFKC", text)
    if MACHINE.search(normalized):
        return "machine"
    if IDENTITY.search(normalized):
        return "identity"
    if PATH.search(normalized):
        return "path"
    if CODE.search(normalized) or ";" in text:
        return "code"
    # Whitespace folding must never turn a split identifier into a visible one.
    if SENSITIVE.search(text) or RISK.search(text) or any(unicodedata.category(c) == "Cf" for c in text):
        return "sensitive"
    compact = " ".join(normalized.split())
    if compact != text and (SENSITIVE.search(compact) or RISK.search(compact)):
        return "sensitive"
    return None


def excerpt(text, limit):
    if _rejection(text):
        return ""
    return _shorten(text, limit)


def _shorten(text, limit):
    value = " ".join(text.split())
    return value if len(value) <= limit else value[: limit - 1] + "…"


def _leading_sentence(text):
    """Never splice across omissions or search for prose inside a paste."""
    fence = None
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        if fence:
            if line == fence:
                fence = None
            continue
        start = re.match(r"(`{3,}|~{3,})", line)
        if start:
            fence = start[1]
            continue
        # A standalone file or URL can precede the actual request.
        if re.fullmatch(r"(?:https?://|[.~]?/|[a-zA-Z]:[\\/])\S+", line):
            continue
        return re.split(r"(?<=[。！？])|(?<=[.!?])\s+", line, maxsplit=1)[0]
    return ""


def _snippet(text):
    reason = _rejection(text)
    if not reason:
        return _shorten(text, SNIPPET_LIMIT), None
    if not text or len(text) > OWNER_LIMIT or MACHINE.match(unicodedata.normalize("NFKC", text)):
        return "", reason
    # Only owner turns may recover one independent sentence. Reapply all
    # privacy checks before truncation, and leave pasted or opaque material out.
    sentence = _leading_sentence(text)
    if (len(sentence) >= 6 and not _rejection(sentence)
            and local_inputs._clean(sentence, agent=True)
            and re.search(r"[一-鿿]{3}|(?:[a-zA-Z]+\s+){2}[a-zA-Z]+", sentence)):
        return _shorten(sentence, SNIPPET_LIMIT), "recovered"
    return "", reason


def inputs(item):
    return _projection(item)[0]


def _projection(item):
    # Keep original conversation ordinals for linking the historical review.
    positions = {}
    for i, msg in enumerate(local_inputs.stats.visible_messages(item), 1):
        positions.setdefault(msg.get("id"), "U" + str(i))
    turns, pointers, reasons = [], {}, Counter()
    for _, key, row, _, clock in messages(item):
        if row["role"] != "user":
            continue
        label = positions[key]
        quote, reason = _snippet(story_sources._owner_message(row, None, True))
        turns.append([clock.strftime("%Y-%m-%d %H:%M:%S"), label, quote])
        pointers[label] = [row["at"], key]
        if reason:
            reasons[reason] += 1
    return turns, pointers, reasons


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
    key, version = obj["metadata"]["id"], obj["version"]
    turns, pointers, reasons = _projection(obj)
    # This private companion is deleted with the input. Neither the original
    # IDs nor the diagnostics belong in the export or a model packet.
    db.execute("""create table if not exists timeline_coverage(
        id text primary key references timeline_inputs on delete cascade,
        version integer not null, reasons text not null, pointers text not null)""")
    db.execute(
        "insert or replace into timeline_inputs values(?,?,?,?)",
        (key, version, SCHEMA, encode(turns)),
    )
    db.execute(
        "insert or replace into timeline_coverage values(?,?,?,?)",
        (key, version, encode(reasons), encode(pointers)),
    )


def coverage(db, allowed=None):
    """Count timeline inputs independently of L2, without rereading any originals."""
    tracked = db.execute(
        "select 1 from sqlite_master where type='table' and name='timeline_coverage'"
    ).fetchone()
    join = "left join timeline_coverage c on c.id=t.id and c.version=t.version" if tracked else ""
    scope = "where s.id in (select value from json_each(:allowed))" if allowed is not None else ""
    rows = db.execute(f"""
        select json_array_length(t.data),
            (select count(*) from json_each(t.data)
             where length(json_extract(value,'$[2]')) > 0),
            {"c.reasons" if tracked else "null"}
        from sessions s left join timeline_inputs t
            on s.id=t.id and s.version=t.version and t.schema_version=:schema
        {join} {scope}
    """, dict(schema=SCHEMA, allowed=encode(list(allowed)) if allowed is not None else None))
    counts = dict(sessions=0, missing=0, user_turns=0, snippets=0, recovered=0,
                  sessions_without_user_turns=0, sessions_with_snippets=0, sessions_without_snippets=0)
    reasons = Counter()
    for turns, snippets, raw in rows:
        counts["sessions"] += 1
        if turns is None:
            counts["missing"] += 1
            continue
        counts["user_turns"] += turns
        counts["snippets"] += snippets
        if not turns:
            counts["sessions_without_user_turns"] += 1
        elif snippets:
            counts["sessions_with_snippets"] += 1
        else:
            counts["sessions_without_snippets"] += 1
        if raw is None:
            if turns > snippets:
                reasons["legacy_unknown"] += turns - snippets
            continue
        saved = json.loads(raw)
        counts["recovered"] += saved.get("recovered", 0)
        for reason in REASONS:
            if reason in saved:
                reasons[reason] += saved[reason]
    return dict(counts, reasons=dict(reasons))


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
            .astimezone(ZONE)
            .strftime("%Y-%m-%d %H:%M:%S")
            for ref, c in row["citations"].items()
        }
    return card


def publish(db, path, generation, items, lookup, current, *, allowed=None):
    """Only expose fully validated summaries. An unfinished session still has L1."""
    expected = missing(db)
    with db:
        for obj in items:
            if (expected.get(obj["item_id"]) == obj["version"]
                    and (allowed is None or obj["metadata"]["id"] in allowed)):
                capture(db, obj)
    rows = db.execute("""
        select s.id,t.data from sessions s join timeline_inputs t
        on s.id=t.id and s.version=t.version and t.schema_version=? order by s.id
    """, (SCHEMA,))
    sessions = [project(lookup(db, key), json.loads(data)) for key, data in rows
                if allowed is None or key in allowed]
    if (allowed is None and missing(db)) or (allowed is not None and len(sessions) != len(allowed)):
        return
    if len({s["id"] for s in sessions}) != len(sessions):
        raise ValueError("Ambiguous timeline IDs")
    payload = dict(
        sessions=sessions,
        terms=list(reviewed_terms(db)) if allowed is None else [],
        updated=datetime.now(ZONE).strftime("%Y-%m-%d %H:%M:%S"),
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
