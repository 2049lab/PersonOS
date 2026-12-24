"""Join known participants by stable ID, never by display name alone. Local only."""

import collections
import json
import re
from datetime import datetime

from memory_scope import folder, readonly, support
from story_sources import connected, digest, plain


def participants(rows):
    base = connected(support / "Hi")
    if not base:
        return {}
    needed = {
        (r["meta"]["item"], r["meta"]["version"])
        for r in rows.values()
        if r["lib"] == "Hi"
    }
    senders = {}
    known = {}
    db = readonly(base / "Kristal/kristal.db")
    for item, v, payload, thread in db.execute(
        "select item_id,version,payload,thread_id from kristal_items where user_id='local' and owner_app_id='personos' and visibility in ('app','domain')"
    ):
        if (item, v) not in needed:
            continue
        data = json.loads(payload)
        direct = str(data.get("context_info", {}).get("chat_type")) == "1"
        for m in data["messages"]:
            who = m.get("sender") or {}
            if m.get("withheld") or m["role"] == "user" or not who.get("id"):
                continue
            name = (who.get("name") or "").strip()
            if not 1 < len(name) <= 40 or re.search(
                r"机器人|通知|助手|服务号|系统消息|bot\b|群公告|^\d+$", name, re.I
            ):
                continue
            key = (item, datetime.fromisoformat(m["at"]), plain(m["content"]))
            ident = digest("Hi/" + who["id"])
            known[ident] = name
            value = (ident, direct, thread)
            if key in senders and senders[key] != value:
                senders[key] = None
            else:
                senders[key] = value
    db.close()
    db = readonly(folder / "kristal.db")
    matched = 0
    for sid, entries, body0 in db.execute(
        """select segment_id,entries,json_extract(i.payload,'$.content[0].text') from kristal_segments s join kristal_segment_sources using(segment_id) join kristal_items i using(item_id) where json_extract(i.metadata,'$.library')='Hi'"""
    ):
        if sid not in rows or rows[sid]["lib"] != "Hi":
            continue
        r = rows[sid]
        turns = []
        for m in json.loads(entries):
            body = m["content"][0]["text"]
            if m.get("role") == "user":
                turns.append(("me", body, False))
                continue
            a, b = m["source"]["locator"]["chars"]
            stamp = body0[a:b].split(" ", 1)[0]
            try:
                when = datetime.fromisoformat(stamp)
            except ValueError:
                when = None
            who = senders.get((r["meta"]["item"], when, body.strip()))
            if who and body in r["text"]:
                turns.append((who[0], body, who[1]))
                matched += 1
            else:
                turns.append((None, body, False))
        r["turns"] = turns
        r["direct"] = any(d for _, _, d in turns)
    db.close()
    print(
        "mapped speakers",
        len(known),
        matched,
        "direct segments",
        sum(bool(r.get("direct")) for r in rows.values()),
    )
    return known


def identities(rows, events, known):
    # A message sent in the same large room is insufficient evidence of contact.
    encounters = collections.defaultdict(dict)
    for eid, e in events.items():
        for sid in e["refs"]:
            r = rows[sid]
            turns = r.get("turns") or []
            {k for k, _, _ in turns if k and k != "me"}
            for i, (k, text, direct) in enumerate(turns):
                if not k or k == "me" or len(text.strip()) < 3:
                    continue
                if not direct:
                    continue
                previous = encounters[k].get(sid)
                if not previous or len(text) > len(previous["quote"]):
                    encounters[k][sid] = dict(eid=eid, quote=text)
    result = {}
    by_name = collections.defaultdict(set)
    for k, n in known.items():
        by_name[n].add(k)
    for k, values in encounters.items():
        if not any(rows[s]["me"] for s in values):
            continue
        result[k] = dict(title=known[k], relation="直接对话", links=values)
    mentions = collections.defaultdict(dict)
    for eid, e in events.items():
        for p in e["people"]:
            n = p["name"]
            if n not in rows[p["sid"]]["text"] or n in {
                "对方",
                "同事",
                "用户",
                "他人",
                "自己",
                "朋友",
                "老师",
                "老板",
                "领导",
                "小朋友",
                "主持人",
                "负责人",
                "面试官",
                "候选人",
                "发言人",
            }:
                continue
            if n.isascii() and len(n) < 3:
                continue
            mentions[n][p["sid"]] = dict(eid=eid, quote=n, role=p["role"])
    # Keep names separate from accounts. No identity inference across streams.
    for name, values in mentions.items():
        if (
            len({x["eid"] for x in values.values()}) < 2
            or len({rows[s]["day"] for s in values}) < 2
        ):
            continue
        if len(by_name[name]) > 1:
            continue
        result[digest("mentions/" + name)] = dict(
            title=name, relation="同名提及 · 身份待核实", links=values
        )
    return result
