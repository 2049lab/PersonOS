"""Mac-only attribution editor over current, permission-filtered source snapshots."""

from __future__ import annotations

import json
from collections import defaultdict
from contextlib import closing
from datetime import datetime

from memory_attribution import _label, load, locked, person_name, write_locked
from story_index import ORIGINAL_PAGE
from story_sources import digest, readonly


def direct_contacts(turns, owner):
    """One representative original per name per two-sided direct conversation."""
    peers = {t["sender"]["id"] for t in turns if t["role"] == "participant" and t.get("sender")}
    if len(peers) != 1 or digest("Hi/sender/" + owner[:32])[:32] in peers:
        return []
    account = digest("Hi/" + owner + "/" + peers.pop())
    result = {}
    position = 0
    for turn in turns:
        start = position + len(turn["at"]) + len(turn["role"]) + 2
        position = start + len(turn["text"]) + 1
        alias = person_name(turn.get("speaker"))
        if (not alias or not turn.get("sender") or turn["role"] != "participant"
                or len(turn["text"].strip()) < 3):
            continue
        try:
            when = datetime.fromisoformat(turn["at"].replace("Z", "+00:00"))
        except ValueError:
            continue
        if when.tzinfo is None:
            continue
        at = when.timestamp()
        if alias not in result or result[alias][2] < at:
            result[alias] = (account, alias, at, start, turn["text"][:160])
    return list(result.values())


def index_contacts(db, rows):
    db.execute("""create table attribution_contacts(
        account text, alias text, at real, source text, position integer, quote text,
        primary key(account,source,position)) without rowid""")
    db.executemany("insert into attribution_contacts values(?,?,?,?,?,?)", (
        (account, alias, at, row["external"], pos, quote)
        for row in rows if row["origin"]["library"] == "Hi"
        for account, alias, at, pos, quote in row.get("contacts", ())
        if row["text"].startswith(quote, pos)
    ))


def _accounts(db, start=None, end=None):
    result = defaultdict(list)
    for account, alias, at, source, position, quote in db.execute("""
        select c.account,c.alias,c.at,c.source,c.position,c.quote
        from attribution_contacts c join originals o on o.id=c.source
        where o.name='Hi' and substr(o.body,c.position+1,length(c.quote))=c.quote
        order by c.at desc,c.source,c.position desc
    """):
        if (start is not None and at < start) or (end is not None and at >= end):
            continue
        result[account].append(dict(id=digest(f"{source}/{position}"), alias=alias, at=at,
                                    name="Hi", quote=quote, source=source, offset=position // ORIGINAL_PAGE))
    return result


def _people(accounts, rules):
    visible = {k for k in accounts if rules.get(k, {}) is not None}
    result = []
    for account in sorted(visible):
        rule = rules.get(account, {})
        target = rule.get("sameAs")
        if target not in visible:
            target = account
        title = rules.get(target, {}).get("title") or accounts[target][0]["alias"]
        by_alias = {}
        for event in accounts[account]:
            by_alias.setdefault(event["alias"], event)
        result.append(dict(id=account, title=title, parent=target,
                           corrected=bool(rule), evidence=list(by_alias.values())))
    return sorted(result, key=lambda x: -x["evidence"][0]["at"])


def _sample(db):
    # Quoted content and locations are always read from the current index.
    seen = set()
    for data, pos, original in db.execute("""
        select r.payload,r.position,o.original from reflection_evidence r
        join originals o on o.id=r.source
        where json_extract(r.payload,'$.kind')='本人发言'
          and json_extract(r.payload,'$.source')=r.source
          and substr(o.body,r.position+1,length(json_extract(r.payload,'$.quote')))=json_extract(r.payload,'$.quote')
    """):
        e = json.loads(data)
        if e["id"] in seen:
            raise ValueError("Ambiguous passage")
        seen.add(e["id"])
        yield dict(id=e["id"], at=e["at"], quote=e["quote"], name=e["name"], source=e["source"],
                   original=original, offset=pos // ORIGINAL_PAGE, position=pos)


def _passages(db):
    """Bind sentence-level directions and longer model passages by occurrence."""
    events, occurrences, mapping = {}, defaultdict(list), {}
    for e in _sample(db):
        events[e["id"]] = e
        occurrences[e["source"], e["at"]].append(e)
    for raw, original in db.execute("""
        select e.payload,o.original from evolution e join originals o on o.id=e.source
        where json_extract(e.payload,'$.source')=e.source
          and substr(o.body,json_extract(e.payload,'$.absolute')+1,length(json_extract(e.payload,'$.quote')))
              =json_extract(e.payload,'$.quote')
    """):
        e = json.loads(raw)
        pos = e["absolute"]
        match = next((p for p in occurrences[e["source"], e["at"]]
                      if pos >= p["position"] and p["quote"].startswith(e["quote"], pos - p["position"])), None)
        if match:
            mapping[e["id"]] = match["id"]
        else:
            events[e["id"]] = dict(id=e["id"], at=e["at"], quote=e["quote"], name=e["name"],
                                   source=e["source"], original=original, offset=pos // ORIGINAL_PAGE)
    return events, mapping


def _encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def _revision(rules):
    return digest(_encode(rules))


def _undoable(rules, accounts, events):
    previous = rules.get("undo")
    if not previous:
        return False
    for section, visible in (("people", accounts), ("projects", events)):
        before, after = previous.get(section, {}), rules.get(section, {})
        for key in before.keys() | after.keys():
            if (key in before) == (key in after) and before.get(key) == after.get(key):
                continue
            if key not in visible:
                return False
            for item in (before.get(key), after.get(key)):
                if section == "people" and item and item.get("sameAs", key) not in visible:
                    return False
    return True


def _edit(rules, command, accounts, events):
    operation = command["operation"]
    if operation == "undo":
        if not _undoable(rules, accounts, events):
            raise ValueError("No current correction")
        return rules["undo"]
    keys = command.get("ids")
    if (not isinstance(keys, list) or not 1 <= len(keys) <= 200
            or not all(isinstance(k, str) for k in keys) or len(set(keys)) != len(keys)):
        raise ValueError("Invalid selection")
    value = command.get("value")
    before = {k: v for k, v in rules.items() if k != "undo"}
    people, projects = dict(before.get("people", {})), dict(before.get("projects", {}))
    if operation in ("assign", "exclude", "automatic"):
        if not set(keys) <= events.keys() or (operation == "assign" and not _label(value)):
            raise ValueError("Invalid project")
        for key in keys:
            if operation == "automatic":
                projects.pop(key, None)
            else:
                projects[key] = value if operation == "assign" else None
    else:
        key = keys[0]
        if len(keys) != 1 or key not in accounts or people.get(key, {}) is None:
            raise ValueError("Unknown account")
        rule = people.get(key, {})
        orphan = "sameAs" in rule and rule["sameAs"] not in accounts
        if orphan:
            rule = {}
        if (operation == "split" and "sameAs" in rule) or (operation == "reset" and orphan):
            del people[key]
        elif operation == "merge":
            if (not isinstance(value, str) or value not in accounts or value == key
                    or people.get(value, {}) is None or "sameAs" in people.get(value, {})
                    or "sameAs" in rule):
                raise ValueError("Invalid merge")
            # Keep a single hop even when a previously reviewed group is joined.
            for child, link in people.items():
                if link and link.get("sameAs") == key:
                    if child not in accounts:
                        raise ValueError("Unavailable group member")
                    people[child] = {"sameAs": value}
            people[key] = {"sameAs": value}
        elif operation == "rename" and "sameAs" not in rule and _label(value):
            people[key] = {"title": value}
        elif operation == "reset" and "title" in rule:
            del people[key]
        else:
            raise ValueError("Invalid correction")
    if people == before.get("people", {}) and projects == before.get("projects", {}):
        return rules
    return dict(version=1, people=people, projects=projects, undo=before)


def review(support, index, stamp, request, current):
    if not index.is_file() or index.is_symlink() or request.get("id") != stamp:
        return dict(status="changed")
    command = request.get("attribution") or {}
    with closing(readonly(index)) as db:
        db.execute("begin")
        if db.execute("select stamp from state").fetchone()[0] != stamp:
            return dict(status="changed")
        accounts = _accounts(db)
        events, _ = _passages(db)
    if command.get("operation"):
        with locked(support) as directory:
            rules = load(support) or {"version": 1}
            if command.get("revision") != _revision(rules):
                return dict(status="changed")
            try:
                updated = _edit(rules, command, accounts, events)
            except ValueError:
                return dict(status="invalid")
            if not current():
                return dict(status="changed")
            write_locked(directory, _encode(updated).encode())
            rules = updated
    else:
        rules = load(support) or {"version": 1}
    projects = rules.get("projects", {})
    term = request.get("query", "").strip().casefold()
    passages = []
    labels = set()
    for key, e in events.items():
        label = projects.get(key)
        if label:
            labels.add(label)
        if term and term not in " ".join((label or "", e["name"], e["quote"])).casefold():
            continue
        passages.append(dict(e, project=label, excluded=key in projects and label is None))
    passages.sort(key=lambda e: (-e["at"], e["id"]))
    offset = max(0, int(request.get("offset", 0)))
    return dict(status="ready", stamp=stamp, attribution=dict(
        revision=_revision(rules), canUndo=_undoable(rules, accounts, events),
        people=_people(accounts, rules.get("people", {})), labels=sorted(labels),
        passages=passages[offset:offset + 100], more=offset + 100 < len(passages)))


def grouped_projects(db, events, rules, request):
    """Group only marked evidence. Unmarked sentences retain the normal discovery path."""
    passages, mapping = _passages(db)
    remaining = [e for e in events if mapping.get(e["id"], e["id"]) not in rules]
    start, end = request.get("start"), request.get("end")
    query = request.get("query", "").strip().casefold()
    groups = defaultdict(list)
    for key, label in rules.items():
        e = passages.get(key)
        if not label or not e or (start is not None and e["at"] < start) or (end is not None and e["at"] >= end):
            continue
        groups[label].append(dict(e, kind="本人发言", horizon=""))
    assigned = []
    for label, evidence in groups.items():
        if query and query not in label.casefold() and not any(query in e["quote"].casefold() for e in evidence):
            continue
        evidence.sort(key=lambda e: (e["at"], e["id"]))
        key = digest("assigned/" + label)[:24]
        stages = [dict(id=block[0]["id"], start=block[0]["at"], end=block[-1]["at"],
                       title=label, events=block)
                  for i in range(0, len(evidence), 8) if (block := evidence[i:i + 8])]
        assigned.append(dict(id=key, title=label, state="已校正", count=len(evidence), stages=stages,
                             start=evidence[0]["at"], end=evidence[-1]["at"]))
    return sorted(assigned, key=lambda g: -g["end"]), remaining


def person_index(path, stamp):
    """Overlay current account decisions on the immutable formal person directory.

    Bind each step by its original direct conversation, so even a formerly merged
    card can be split. A name (including a mention) can never join a step.
    """
    import sqlite3

    rules = load(path.parents[2]).get("people", {})
    db = sqlite3.connect(":memory:", uri=True)
    try:
        db.execute("attach database ? as snapshot", (path.as_uri() + "?mode=ro",))
        db.execute("begin")
        if db.execute("select stamp from snapshot.state").fetchone()[0] != stamp:
            return db
        if not db.execute("select 1 from snapshot.sqlite_master where type='table' "
                          "and name='attribution_contacts'").fetchone():
            return db
        accounts = _accounts(db)
        if not accounts:
            return db
        # Do not migrate a legacy identity just because the editor was opened.
        if not rules and not db.execute("""
            select 1 from snapshot.stories s join attribution_contacts c
                on s.id='person:' || substr(c.account,1,44) where s.kind='person' limit 1
        """).fetchone():
            return db
        # Keep temporary copies limited to people. All other tables, including
        # originals and state, resolve to the attached read-only edition.
        visible = {p["id"]: p for p in _people(accounts, rules)}
        db.execute("create table stories as select * from snapshot.stories where kind='person'")
        db.execute("create unique index directory_people on stories(id)")
        db.execute("""create table steps as select p.* from main.stories s
                      cross join snapshot.steps p on s.id=p.story order by p.rowid""")
        db.execute("create index directory_steps on steps(story,at)")
        db.execute("create table bindings(source text primary key, target text)")
        db.executemany("insert into bindings values(?,?)", (
            (source, "person:" + visible[key]["parent"][:44] if key in visible else None)
            for key, entries in accounts.items() for source in {e["source"] for e in entries}
        ))
        # A legacy card with unbound steps retains those steps. Renaming or
        # merging that card based on a partial match would grant false evidence.
        db.execute("""create table rebound as
            select s.id from main.stories s join main.steps p on p.story=s.id
            left join bindings b on b.source=p.source
            where s.names='直接对话' group by s.id having count(b.source)=count(*)""")
        # Never add a bound step to a pre-existing card we could not fully verify.
        db.execute("""delete from rebound where id in (
            select p.story from main.steps p join bindings b on b.source=p.source
            join main.stories s on s.id=b.target where s.id not in (select id from rebound)
        )""")
        db.execute("""update main.steps set story=(select target from bindings where source=steps.source)
                      where story in (select id from rebound)""")
        db.execute("delete from main.steps where story is null")
        db.execute("delete from main.stories where id in (select id from rebound)")
        # Only names supported by the rebound steps belong in this historical list.
        targets = {"person:" + p["parent"][:44]: p["parent"] for p in visible.values()}
        aliases = defaultdict(set)
        for key, alias in db.execute("""
            select p.story,c.alias from main.steps p join attribution_contacts c on p.source=c.source
        """):
            aliases[key].add(alias)
        for key, at, count in db.execute("""
            select p.story,max(p.at),count(distinct p.source) from main.steps p
            left join main.stories s on p.story=s.id where s.id is null group by p.story
        """).fetchall():
            target = targets[key]
            summary = "Hi · " + target[:8] + " · " + "、".join(sorted(aliases[key]))
            db.execute("insert into main.stories values(?,?,?,?,?,?,?,?)",
                       (key, "person", visible[target]["title"], summary, "直接对话", at, count, 0))
        db.execute("pragma query_only=on")
        return db
    except BaseException:
        db.close()
        raise
