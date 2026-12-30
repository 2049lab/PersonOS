"""Bind local person cards to verified speakers or to explicitly unverified mentions."""

from __future__ import annotations

import collections
import json
import re
import unicodedata
from contextlib import closing
from datetime import datetime

from memory_scope import folder, readonly, support
from story_sources import _account_id, _conversation, connected, digest

_GENERIC = set("对方 同事 用户 他人 自己 朋友 老师 老板 领导 小朋友 主持人 负责人 面试官 候选人 发言人".split())


def _name(value):
    if not isinstance(value, str):
        return ""
    value = " ".join(value.split())
    if not 1 < len(value) <= 40 or not value.isprintable() or re.search(
        r"机器人|通知|助手|服务号|系统消息|bot\b|群公告|^\d+$", value, re.I
    ):
        return ""
    return value


def _normal(value):
    return unicodedata.normalize("NFKC", value).casefold()


def _chat(data, base):
    """Reproduce the exact source offsets used by memory_segments.restore."""
    owner = _account_id(base / "Kristal")
    turns, owners = _conversation(
        data["messages"], chat=True, group=True, account=owner, agent=False
    )
    authored = {t["start"]: t["text"] for t in owners}
    direct = str((data.get("context_info") or {}).get("chat_type")) == "1"
    peers = {t["sender"]["id"] for t in turns if t["role"] == "participant" and t.get("sender")}
    direct = direct and len(peers) == 1 and digest("Hi/sender/" + owner)[:32] not in peers
    lines, positions = [], {}
    pos = 0
    for i, turn in enumerate(turns):
        header = turn["at"] + " " + turn["role"] + " "
        line = header + turn["text"]
        end = pos + len(line) + int(i + 1 < len(turns))
        key = (pos, end)
        if pos + len(header) in authored:
            positions[key] = ("me", authored[pos + len(header)])
        elif direct and turn["role"] == "participant" and turn.get("sender"):
            name = _name(turn.get("speaker"))
            when = datetime.fromisoformat(turn["at"].replace("Z", "+00:00"))
            if name and when.tzinfo is not None:
                account = digest("Hi/" + base.name + "/" + turn["sender"]["id"])
                positions[key] = (account, name, when.timestamp())
        lines.append(line)
        pos = end
    return digest("\n".join(lines)), positions


def participants(rows):
    needed = set()
    for r in rows.values():
        if r["lib"] == "Hi":
            # A role parsed from a flattened chat line alone cannot authenticate the owner.
            r.update(me=[], direct=False, turns=[], conversation=None)
            needed.add((r["meta"]["item"], r["meta"]["version"]))
    if not needed:
        return {}
    base = connected(support / "Hi")
    if not base or not (base / "progress.sqlite3").is_file():
        return {}
    with closing(readonly(base / "progress.sqlite3")) as db:
        allowed = {digest(c + "/" + t) for c, t in db.execute("select chat,topic from eligible")}
    chats = {}
    with closing(readonly(base / "Kristal/kristal.db")) as db:
        for item, v, payload, thread in db.execute("""
            select item_id,version,payload,thread_id from kristal_items
            where user_id='local' and account_domain='default' and owner_app_id='personos'
              and visibility in ('app','domain') and kind='conversation' and subtype='chat.im'
        """):
            if (item, v) in needed and thread in allowed:
                data = json.loads(payload)
                if not data.get("withheld"):
                    chats[item, v] = (digest(base.name + "/" + thread), *_chat(data, base))

    known = collections.defaultdict(set)
    with closing(readonly(folder / "kristal.db")) as db:
        for sid, entries, raw, meta in db.execute("""
            select segment_id,entries,json_extract(i.payload,'$.content[0].text'),i.metadata
            from kristal_segments s join kristal_segment_sources using(segment_id)
            join kristal_items i using(item_id) where json_extract(i.metadata,'$.library')='Hi'
        """):
            r = rows.get(sid)
            if not r or r["lib"] != "Hi":
                continue
            m = json.loads(meta)
            key = m["item"], m["version"]
            if key not in chats or key != (r["meta"]["item"], r["meta"]["version"]):
                continue
            thread, checksum, positions = chats[key]
            if digest(raw) != checksum:
                continue
            r["conversation"] = thread
            for entry in json.loads(entries):
                a, b = entry["source"]["locator"]["chars"]
                body = entry["content"][0]["text"]
                who = positions.get((a, b))
                if not who or not body.strip() or body not in r["text"]:
                    continue
                parts = raw[a:b].split(" ", 2)
                if (len(parts) != 3 or parts[1] != entry.get("role")
                        or parts[2].rstrip("\n") != body):
                    continue
                if who[0] == "me":
                    if who[1] in body:
                        r["me"].append(who[1])
                else:
                    account, name, at = who
                    known[_normal(name)].add(account)
                    r["turns"].append(dict(account=account, alias=name, at=at, quote=body))
                    r["direct"] = True
    return known


def identities(rows, events, known):
    """Retain account evidence before user grouping so corrections remain reversible."""
    encounters = collections.defaultdict(dict)
    mentions = collections.defaultdict(dict)
    for eid, e in events.items():
        refs = set(e["refs"])
        for sid in refs:
            for turn in rows[sid].get("turns", ()):
                if len(turn["quote"].strip()) < 3:
                    continue
                key = turn["account"]
                values = encounters[key]
                link = values.setdefault(sid, dict(eid=eid, quote="", account=key, aliases={}))
                if len(turn["quote"]) > len(link["quote"]):
                    link["quote"] = turn["quote"]
                alias = turn["alias"]
                link["aliases"][alias] = max(turn["at"], link["aliases"].get(alias, turn["at"]))
        for p in e["people"]:
            sid, name = p["sid"], _name(p["name"])
            if (sid not in refs or not name or name in _GENERIC or name not in rows[sid]["text"]
                    or (name.isascii() and len(name) < 3) or len(known.get(_normal(name), ())) > 1):
                continue
            r = rows[sid]
            stream = r.get("conversation") if r["lib"] == "Hi" else r["meta"].get("item")
            if not stream:
                continue
            # A model-proposed role is not evidence of participation.
            mentions[r["lib"], stream, name][sid] = dict(eid=eid, quote=name)

    result = {}
    for account, links in encounters.items():
        if not any(rows[s]["me"] for s in links):
            continue
        latest = max((at, name) for link in links.values() for name, at in link["aliases"].items())
        result[account] = dict(title=latest[1], relation="直接对话", links=links)
    for scope, links in mentions.items():
        if len({x["eid"] for x in links.values()}) < 2 or len({rows[s]["day"] for s in links}) < 2:
            continue
        key = digest("mentions/" + json.dumps(scope, ensure_ascii=False))
        result[key] = dict(title=scope[-1], relation="同名提及 · 身份待核实", links=links)
    return result


def reviewed_people(people, rules):
    """An explicit merge needs two independently supported, still-visible accounts."""
    grouped = {}
    for key, person in people.items():
        rule = rules.get(key, {})
        if rule is None:
            continue
        direct = person["relation"] == "直接对话"
        target = rule.get("sameAs")
        if (not direct or not target or people.get(target, {}).get("relation") != "直接对话"):
            target = key
        entry = grouped.setdefault(target, dict(people[target], links={}))
        if entry["links"].keys() & person["links"].keys():
            raise ValueError("Ambiguous direct conversation")
        entry["links"].update(person["links"])
        if direct:
            if title := rules.get(target, {}).get("title"):
                entry.update(title=title, corrected=True)
            if target != key:
                entry["corrected"] = True
    return grouped
