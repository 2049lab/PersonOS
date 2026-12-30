"""Keep evidence clocks, snapshot dates and the time we learned each version distinct."""

from __future__ import annotations

import hashlib
import json
import re
from collections import Counter
from datetime import date, datetime
from functools import partial

from channels import OWNER, disabled, enabled
from collect import archive_zone, encode

FIELDS = dict(
    core="底色",
    pursuits="追求",
    emotional_state="心情",
    situation="生活近况",
    disposition="性格",
    self_story="自我叙述",
    flaws="盲点",
    tension="两难",
    relating="相处方式",
    arc="变化轨迹",
    life_timeline_experience="走过的路",
    growth="成长",
    parallel="平行叙事",
    mbti="性格类型",
    stress_index="压力指数",
)
TITLES = dict(
    profile="画像",
    current="当前画像",
    letter="来信",
    graph="关系图",
    person="人物",
    shared="共同经历",
    life="人生事件",
    fact="事件记录",
    chapter="人生叙事",
    todo="待办",
    recording="录音",
    event="录音事件",
    activities="活动",
    clips="声音",
)
STATE_NAMES = dict(
    ready="已定稿",
    processing="临时稿",
    unavailable="暂不可读",
    empty="空稿",
    pending="待同步",
    review_pending="等待审核",
)
DATE_LABEL = re.compile(r"^(\d{4}-\d\d-\d\d)(?: · (发生|谈到|打算|转述|回忆))?$")


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


def instant(ms, zone):
    if type(ms) is not int or ms < 0:
        raise ValueError("invalid-clock")
    return datetime.fromtimestamp(ms / 1000, zone).isoformat(timespec="milliseconds")


def date_label(label):
    match = DATE_LABEL.fullmatch(label or "")
    if match:
        try:
            return date.fromisoformat(match[1]).isoformat(), match[2]
        except ValueError:
            pass
    return None, None


def clock(value, observed, zone):
    if not value:
        return instant(observed, zone), "observed"
    if isinstance(value, int):
        return instant(value, zone), "instant"
    if re.fullmatch(r"\d{4}(-\d\d){0,2}", value):
        precision = {4: "year", 7: "month", 10: "day"}[len(value)]
        date.fromisoformat(value + "-01" * (2 - value.count("-")))
        return value, precision
    t = datetime.fromisoformat(value)
    if not t.tzinfo:
        raise ValueError("missing-zone")
    return t.astimezone(zone).isoformat(timespec="milliseconds"), "instant"


def lines(*parts):
    return "\n".join(str(p) for p in parts if p)


def display(value):
    if isinstance(value, dict):
        return " · ".join(str(v) for v in value.values() if v is not None)
    return str(value)


def row(zone, kind, key, when, seen, basis, title, body, **meta):
    at, precision = clock(when, seen, zone)
    return dict(
        kind=kind,
        id=digest(kind + "/" + key),
        at=at,
        seen=instant(seen, zone),
        basis=basis if when is not None else "首次看到",
        precision=precision,
        title=title or TITLES[kind],
        body=body or "",
        meta=meta,
    )


def versions(db, kind):
    for key, raw, seen in db.execute(
        "SELECT key,body,observed FROM snapshots WHERE kind=? ORDER BY key,observed", (kind,)
    ):
        yield key, json.loads(raw), seen


def cached(db, kind):
    for key, raw, seen in db.execute(
        "SELECT key,body,observed FROM cache WHERE kind=? ORDER BY key", (kind,)
    ):
        yield key, json.loads(raw), seen


def profiles(db):
    zone = archive_zone(db)
    emit = partial(row, zone)
    previous, known = {}, {}
    for kind in ("profile", "current"):
        for key, snap, seen in sorted(
            versions(db, kind), key=lambda item: (item[1].get("as_of") or instant(item[2], zone), item[2])
        ):
            values = snap["portrait"]
            signature = encode(values)
            if kind == "current" and signature in known:
                continue
            fields = {FIELDS.get(k, k): display(v) for k, v in values.items()}
            changed = [k for k in dict.fromkeys([*previous, *fields]) if previous.get(k) != fields.get(k)]
            when = snap.get("as_of")
            label = "、".join(changed[:3]) + ("等有更新" if len(changed) > 3 else "有更新")
            if not previous or not changed:
                label = "画像快照" if not previous else "与上版相同"
            yield emit(
                kind,
                key + "/" + str(seen),
                when,
                seen,
                "画像截至",
                label,
                "\n\n".join(k + "\n" + v for k, v in fields.items()),
                as_of=when,
                fields=fields,
                changed=changed if previous else [],
            )
            previous = fields
            known[signature] = when
    letters = set()
    for key, snap, seen in versions(db, "letter"):
        identity = (snap.get("as_of"), snap.get("letter"))
        if not identity[1] or identity in letters:
            continue
        letters.add(identity)
        # Historical snapshots read together may share their first observation millisecond.
        uid = str(seen) if key == "current" else key + "/" + str(seen)
        yield emit("letter", uid, snap.get("as_of"), seen, "来信日期", "人生来信", snap["letter"])
    for key, snap, seen in versions(db, "graph"):
        names = {
            p["person_id"]: p.get("name") or ("本人" if p["is_user"] else "未命名") for p in snap["nodes"]
        }
        nodes = [
            " · ".join(
                filter(
                    None,
                    [
                        names[p["person_id"]],
                        p.get("relation_to_user"),
                        p.get("tie_strength"),
                        p.get("summary"),
                    ],
                )
            )
            for p in snap["nodes"]
        ]
        edges = [
            " · ".join(
                filter(
                    None,
                    [
                        names.get(e.get("from_person_id"), "未命名")
                        + " → "
                        + names.get(e.get("to_person_id"), "未命名"),
                        e.get("type"),
                        e.get("description"),
                    ],
                )
            )
            for e in snap["edges"]
        ]
        yield emit(
            "graph",
            str(seen),
            None,
            seen,
            "",
            f"关系图 · {len(nodes)} 人，{len(edges)} 条关系",
            lines(*nodes, *edges),
            nodes=len(nodes),
            edges=len(edges),
        )


MODES = dict(happened="发生", mentioned="谈到", planned="打算", recalled="回忆", reported="转述")


def structured_story(kind, key, record, seen, emitted, emit):
    person = kind == "person"
    title = record.get("name" if person else "title") or TITLES[kind]
    facts = record.get("shared_experiences" if person else "entries", [])
    for fact in facts:
        text = fact["text" if person else "fact"]
        mode = MODES.get(fact.get("mode"))
        stamp = fact.get("start_at") or fact.get("day")
        uid = encode([key, stamp, mode, text])
        if uid in emitted:
            continue
        emitted.add(uid)
        yield emit(
            "shared" if person else "fact",
            uid,
            stamp,
            seen,
            "共同经历" if person else mode or "记录日期",
            title,
            text,
            source_id=key,
            mode=mode,
            ended_at=fact.get("end_at"),
            mentioned_at=fact.get("mentioned_at"),
            source_timezone=fact.get("timezone"),
            source_precision=fact.get("precision"),
        )
    if person:
        body = lines(
            *(
                record.get(k)
                for k in ("relation_to_user", "relation_status", "identity", "traits", "dynamics")
            )
        )
    else:
        story = record.get("story") or {}
        body = lines(
            record.get("category"),
            record.get("status"),
            record.get("outcome"),
            story.get("logline"),
            story.get("narrative"),
            " · ".join(record.get("themes") or []),
        )
    yield emit(
        kind,
        key + "/" + str(seen),
        record.get("as_of"),
        seen,
        "资料截至",
        title,
        body,
        source_id=key,
        generated_at=record.get("generated_at"),
        updated_at=record.get("updated_at"),
    )


def stories(db, kind):
    emit = partial(row, archive_zone(db))
    emitted = set()
    for key, group, seen in versions(db, kind):
        if isinstance(group, dict):
            yield from structured_story(kind, key, group, seen, emitted, emit)
            continue
        # Preserve previously archived documents as-is without reinterpreting their labels.
        title = group[0]["title"]
        summary, period = [], None
        for record in group:
            category = record["kind"]
            if category in ("event-facts", "shared"):
                for b in record["blocks"]:
                    label, text = b.get("label", ""), b["text"]
                    uid = encode([key, category, label, text])
                    if uid in emitted:
                        continue
                    emitted.add(uid)
                    stamp, mode = date_label(label)
                    basis = "共同经历" if category == "shared" else mode or "记录日期"
                    yield emit(
                        "shared" if category == "shared" else "fact",
                        uid,
                        stamp,
                        seen,
                        basis,
                        title,
                        text if stamp else lines(label, text),
                        source_id=key,
                        mode=mode,
                    )
            else:
                summary.append(record.get("subtitle"))
                for b in record["blocks"]:
                    if b.get("label") == "涉及日期":
                        period = b["text"]
                    summary.append("　".join(filter(None, [b.get("label"), b["text"]])))
        if any(summary):
            # A narrative may concern the past, but its contents were learned later.
            yield emit(
                kind,
                key + "/" + str(seen),
                None,
                seen,
                "",
                title,
                lines(*summary),
                source_id=key,
                period=period,
            )


def insights(db):
    emit = partial(row, archive_zone(db))
    yield from profiles(db)
    yield from stories(db, "person")
    yield from stories(db, "life")
    for key, chapter, seen in versions(db, "chapter"):
        yield emit(
            "chapter",
            key + "/" + str(seen),
            chapter.get("period"),
            seen,
            "叙事周期",
            chapter.get("title"),
            chapter.get("content"),
            level=chapter["level"],
            memory_id=key,
        )
    for key, todo, seen in versions(db, "todo"):
        yield emit(
            "todo",
            key + "/" + str(seen),
            todo.get("updated_at"),
            seen,
            "待办更新",
            ("已完成 · " if todo["completed"] else "未完成 · ") + todo["text"],
            lines(todo.get("assignee"), "截止 " + todo["due_date"] if todo.get("due_date") else None),
            todo_id=key,
            recording_id=todo.get("recording_id"),
            event_id=todo.get("event_id"),
            due_date=todo.get("due_date"),
            completed=todo["completed"],
        )


def recording_rows(db):
    emit = partial(row, archive_zone(db))
    include_text = enabled(db, "transcript")
    status = dict(db.execute("SELECT key,state FROM queue WHERE kind='transcript'"))
    for rid, r, seen in cached(db, "recording"):
        state = status.get(rid, "pending") if include_text else "逐字稿未同步"
        yield emit(
            "recording",
            rid,
            r["started_at"],
            seen,
            "录音开始",
            r.get("title") or "录音",
            lines(STATE_NAMES.get(state, state), str(r["duration_ms"] // 1000) + " 秒"),
            recording_id=rid,
            ended_at=r.get("ended_at"),
            duration_ms=r["duration_ms"],
            audio_local=False,
            status=state,
        )
    for key, ev, seen in cached(db, "event"):
        yield emit(
            "event",
            key,
            ev["started_at"],
            seen,
            "事件开始",
            ev.get("title"),
            ev.get("summary") or ev.get("short_summary"),
            recording_id=ev["recording_id"],
            event_id=ev["event_id"],
            ended_at=ev.get("ended_at"),
            truncated=ev["summary_partial"],
            todos_partial=ev.get("todos_partial"),
        )
    for kind in ("activities", "clips"):
        for stamp, items, seen in cached(db, kind):
            numbers = Counter()
            for item in items:
                if kind == "activities":
                    start, end = item["started_at"], item.get("ended_at")
                    if not item.get("scenes"):
                        continue
                    title = " · ".join(item["scenes"])
                    body = "事件场景"
                else:
                    start, end = item["start_at_ms"], item["end_at_ms"]
                    title, body = item["title"], item["category_id"]
                identity = encode([stamp, start, end])
                numbers[identity] += 1
                yield emit(
                    kind,
                    identity + "/" + str(numbers[identity]),
                    start,
                    seen,
                    "活动区间" if kind == "activities" else "声音区间",
                    title,
                    body,
                    ended_at=end,
                    scene_ids=item.get("scene_ids") if kind == "activities" else None,
                )


def all_rows(db):
    off = disabled(db)
    return [r for r in (*insights(db), *recording_rows(db)) if OWNER[r["kind"]] not in off]


def document(entry, zone, external_id=None):
    at = entry["at"]
    if entry["precision"] in ("year", "month", "day"):
        start = date.fromisoformat(at + "-01" * (2 - at.count("-")))
        at = datetime.combine(start, datetime.min.time(), zone).isoformat()
    metadata = {k: v for k, v in entry["meta"].items() if k != "fields" and v is not None}
    metadata.update(
        record_type=entry["kind"],
        observed_at=entry["seen"],
        time_basis=entry["basis"],
        precision=entry["precision"],
        source_time=entry["at"],
        sync_id=entry["id"],
    )
    title = TITLES[entry["kind"]] + " · " + entry["title"]
    body = lines(entry["basis"] + " " + entry["at"], title, entry["body"])
    return dict(
        schema_version="1.0",
        kind_version="1",
        kind="document",
        subtype="doc",
        external_id=external_id or "sayver-mcp-" + entry["id"],
        visibility="app",
        occurred_at=at,
        source={"origin": "x.personos.sayver"},
        metadata=metadata,
        payload={"title": title[:220], "content": [{"type": "text", "text": body}]},
    )


def transcript_chunks(rid, start, title, data, seen, zone):
    chunks, messages, size = [], [], 0
    for offset, turn in enumerate(data["rows"]):
        text = turn["text"]
        if not text.strip():
            continue
        if turn["start_ms"] < 0 or turn["end_ms"] < turn["start_ms"]:
            raise ValueError("bad-offset")
        info = {k: v for k, v in turn.items() if k != "text"}
        uid = turn.get("utterance_id") or digest(encode([rid, data["version"], offset]))
        info["utterance_id"] = uid
        message = dict(
            id=uid,
            at=instant(start + turn["start_ms"], zone),
            role="user" if turn.get("is_self") is True else "participant",
            content=[dict(type="text", text=text), dict(type="json", data=info)],
        )
        length = len(encode(message).encode())
        if messages and (len(messages) == 180 or size + length > 384000):
            chunks.append(messages)
            messages, size = [], 0
        messages.append(message)
        size += length
    if messages:
        chunks.append(messages)
    for i, group in enumerate(chunks):
        meta = dict(
            record_type="transcript",
            recording_id=rid,
            output_version=data["version"],
            is_final=data["status"] == "ready",
            chunk=i,
            observed_at=instant(seen, zone),
            sync_id=digest(encode([rid, data["version"], i, group])),
        )
        yield dict(
            schema_version="1.0",
            kind_version="1",
            kind="conversation",
            subtype="transcript.ambient",
            external_id="sayver-mcp-" + meta["sync_id"],
            thread_id="sayver-ambient-" + digest(rid),
            visibility="app",
            occurred_at=group[0]["at"],
            source={"origin": "x.personos.sayver"},
            metadata=meta,
            payload=dict(title=title or "录音", messages=group),
        )
