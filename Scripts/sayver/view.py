"""Make a local-only, disposable timeline. No credentials, remote embeds or audio."""

from __future__ import annotations

import json
import secrets
from datetime import UTC, datetime, timedelta

from channels import OWNER, disabled, group_choices
from collect import archive_zone
from mcp import STATE
from playback import recording_key
from project import TITLES, cached, digest


def script(path, content):
    tmp = path.with_name("." + secrets.token_hex(12))
    try:
        tmp.write_text(content, encoding="utf8")
        tmp.replace(path)
    finally:
        tmp.unlink(missing_ok=True)


def js(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).replace("<", r"\u003c")


def health(result):
    script(STATE / "health.js", "window.syncProblem=null;window.sayver.status=" + js(result) + ";\n")


def refresh(db, rows, result):
    # Use local references identical to those used by earlier reviewed reading exports.
    entries = []
    zone = archive_zone(db)
    off = disabled(db)
    recordings = {}
    for entry in rows:
        if OWNER[entry["kind"]] in off:
            continue
        meta = entry["meta"]
        public = {
            k: v
            for k, v in meta.items()
            if k
            in (
                "level",
                "fields",
                "changed",
                "mode",
                "period",
                "due_date",
                "ended_at",
                "duration_ms",
                "status",
                "truncated",
            )
        }
        rid = meta.get("recording_id")
        if rid:
            public["recording"] = recording_key(rid)
            if entry["kind"] == "event":
                public["event"] = "ev-" + digest(rid + "|" + meta["event_id"])[:24]
        entries.append({**entry, "id": entry["id"][:24], "meta": public})
        if entry["kind"] == "recording" and rid:
            recordings[rid] = entries[-1]
    if len({x["id"] for x in entries}) != len(entries):
        raise ValueError("duplicate-view-id")
    detail = STATE / "texts"
    detail.mkdir(mode=0o700, exist_ok=True)
    active = set()
    transcripts = cached(db, "transcript") if "transcript" not in off else ()
    for rid, data, observed in transcripts:
        recording = recordings.get(rid)
        if not recording:
            continue
        key = recording_key(rid)
        # One pointer per local day, including speech after midnight. Keep all text in its sidecar.
        start = datetime.fromisoformat(recording["at"]).astimezone(UTC)
        days = recording["meta"]["days"] = {}
        for index, turn in enumerate(data["rows"]):
            stamp = (start + timedelta(milliseconds=turn["start_ms"])).astimezone(zone)
            days.setdefault(stamp.date().isoformat(), index)
        file = detail / (key + "-" + str(observed) + ".js")
        active.add(file)
        if not file.exists():
            items = [
                [t["start_ms"], t.get("speaker_display_name") or t.get("speaker_label"), t["text"]]
                for t in data["rows"]
            ]
            script(file, "window.showTranscript(" + js(key) + "," + js(items) + ");\n")
    versions = {f.stem.split("-")[0]: f.name for f in active}
    value = dict(
        timezone=zone.key,
        options=group_choices(db),
        rows=entries,
        types=TITLES,
        status={**result, "disabled": sorted(off)},
        texts=versions,
    )
    script(STATE / "data.js", "window.sayver=" + js(value) + ";\n")
    health(value["status"])
    for old in detail.glob("*.js"):
        if old not in active:
            old.unlink()
