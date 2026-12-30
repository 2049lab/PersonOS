"""Mac-only attribution editor over current, permission-filtered source snapshots."""

from __future__ import annotations

import json
from collections import defaultdict
from contextlib import closing, nullcontext
from datetime import datetime

from memory_attribution import _label, load, locked, person_name, write_locked
from story_index import ORIGINAL_PAGE
from story_sources import digest, readonly
from person_profiles import describe, pair
from person_sources import channels, fingerprint, snapshot, update_import


def direct_contacts(turns, owner):
    """Retain bounded, separately locatable observations, including repeated exchanges."""
    peers = {t["sender"]["id"] for t in turns if t["role"] == "participant" and t.get("sender")}
    if len(peers) != 1 or digest("Hi/sender/" + owner[:32])[:32] in peers:
        return []
    account = digest("Hi/" + owner + "/" + peers.pop())
    result = []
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
        result.append((account, alias, at, start, turn["text"][:240]))
    latest = sorted(result, key=lambda x: -x[2])
    selected = latest[:96]
    names = {e[1] for e in selected}
    for entry in latest[96:]:
        if entry[1] not in names:
            selected.append(entry)
            names.add(entry[1])
    return selected


def index_contacts(db, rows):
    db.execute("""create table attribution_contacts(
        account text, alias text, at real, source text, position integer, quote text,
        primary key(account,source,position)) without rowid""")
    db.executemany("insert into attribution_contacts values(?,?,?,?,?,?)", (
        (account, alias, at, row["external"], pos, quote)
        for row in rows if row["origin"]["library"] in ("Hi", "Feishu")
        for account, alias, at, pos, quote in row.get("contacts", ())
        if row["text"].startswith(quote, pos)
    ))
    db.execute("""create table attribution_owner(
        account text, source text, at real, position integer, quote text,
        primary key(account,source,position)) without rowid""")
    db.executemany("insert into attribution_owner values(?,?,?,?,?)", (
        (row["contacts"][0][0], row["external"], datetime.fromisoformat(t["at"].replace("Z", "+00:00")).timestamp(),
         t["start"], t["text"][:240])
        for row in rows if row.get("contacts") for t in row.get("contact_owner", ())[-96:]
        if row["text"].startswith(t["text"], t["start"])
    ))


def _accounts(db, start=None, end=None, *, state=None, own=None):
    result = defaultdict(list)
    for account, alias, at, source, position, quote, name in db.execute("""
        select c.account,c.alias,c.at,c.source,c.position,c.quote,o.name
        from attribution_contacts c join originals o on o.id=c.source
        where o.name in ('Hi','飞书') and substr(o.body,c.position+1,length(c.quote))=c.quote
        order by c.at desc,c.source,c.position desc
    """):
        if (start is not None and at < start) or (end is not None and at >= end):
            continue
        result[account].append(dict(id=digest(f"{source}/{position}"), alias=alias, at=at,
                                    name=name, quote=quote, source=source, offset=position // ORIGINAL_PAGE))
    if own is not None:
        for key, source, at, pos, quote, name in db.execute("""
            select c.account,c.source,c.at,c.position,c.quote,o.name from attribution_owner c
            join originals o on o.id=c.source where substr(o.body,c.position+1,length(c.quote))=c.quote
        """):
            if key in result:
                own[key].append(dict(id=digest(f"{source}/{pos}"), at=at, name=name, quote=quote,
                                     source=source, offset=pos // ORIGINAL_PAGE, me=True))
    for key, entries in channels(state or {}):
        for event in entries:
            if event["me"]:
                if own is not None:
                    own[key].append(event)
            else:
                result[key].append(event)
        result[key].sort(key=lambda e: -e["at"])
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
        result.append(dict(id=account, title=title, parent=target, name=accounts[account][0]["name"],
                           corrected=bool(rule), evidence=list(by_alias.values())))
    return sorted(result, key=lambda x: -x["evidence"][0]["at"])


def index_passages(db, rows):
    """Keep exact owner occurrences stable when the monthly model sample changes."""
    from reflect_evidence import index_evidence

    db.execute("""create table attribution_passages(
        id text primary key, source text, at real, position integer, quote text, name text
    ) without rowid""")

    def capture(items):
        db.executemany("insert into attribution_passages values(?,?,?,?,?,?)", (
            (e["id"], e["source"], e["at"], pos, e["quote"], e["name"]) for pos, e in items
        ))

    index_evidence(db, rows, owner_passages=capture)
    db.execute("create index attribution_occurrence on attribution_passages(source,at,position)")
    # A sentence already present in a longer model passage must have just one
    # control. Never join identical text at two different positions.
    db.execute("""
        insert into attribution_passages
        select coalesce(json_extract(e.payload,'$.review'),e.id),e.source,e.at,
               json_extract(e.payload,'$.absolute'),json_extract(e.payload,'$.quote'),json_extract(e.payload,'$.name')
        from evolution e where not exists (
            select 1 from attribution_passages p where p.source=e.source and p.at=e.at
            and p.position<=json_extract(e.payload,'$.absolute')
            and substr(p.quote,json_extract(e.payload,'$.absolute')-p.position+1,
                       length(json_extract(e.payload,'$.quote')))=json_extract(e.payload,'$.quote')
        )
    """)
    db.execute("drop index attribution_occurrence")
    db.execute("create index attribution_recent on attribution_passages(at desc,id)")


def _passages(db, keys=None, *, offset=0, match=None):
    if keys is not None:
        where = "and p.id in (select value from json_each(?))"
        args = (json.dumps(list(keys)),)
    else:
        where = "order by p.at desc,p.id limit 101 offset ?"
        if match:
            db.create_function("review_match", 3, match)
            where = "and review_match(p.id,p.name,p.quote) " + where
        args = (offset,)
    for key, source, at, pos, quote, name, original in db.execute(f"""
        select p.id,p.source,p.at,p.position,p.quote,p.name,o.original
        from attribution_passages p join originals o on o.id=p.source
        where substr(o.body,p.position+1,length(p.quote))=p.quote {where}
    """, args):
        yield pos, dict(id=key, source=source, at=at, quote=quote, name=name,
                        original=original, offset=pos // ORIGINAL_PAGE)


def _encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def _revision(rules, state):
    return digest(_encode(rules) + fingerprint(state))


def _undoable(rules, accounts, events):
    previous = rules.get("undo")
    if not previous:
        return False
    for k in set(previous.get("apart", [])) ^ set(rules.get("apart", [])):
        if k[:64] not in accounts or k[64:] not in accounts:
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


class SeparationConflict(ValueError):
    """An indirect merge cannot silently invalidate an earlier separation."""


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
    apart = set(before.get("apart", []))
    people, projects = dict(before.get("people", {})), dict(before.get("projects", {}))
    if operation in ("assign", "exclude", "automatic"):
        if not set(keys) <= events or (operation == "assign" and not _label(value)):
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
            rule = {"title": rule["title"]} if "title" in rule else {}
        if operation == "split" and "sameAs" in rule:
            apart.add(pair(key, rule["sameAs"]))
        if operation == "different":
            if (not isinstance(value, str) or value not in accounts or value == key
                    or people.get(value, {}) is None or "sameAs" in people.get(value, {}) or "sameAs" in rule):
                raise ValueError("Invalid separation")
            apart.add(pair(key, value))
        elif operation == "split" and "sameAs" in rule and "title" in rule:
            people[key] = {"title": rule["title"]}
        elif (operation == "split" and "sameAs" in rule) or (operation == "reset" and orphan):
            del people[key]
        elif operation == "merge":
            if (not isinstance(value, str) or value not in accounts or value == key
                    or people.get(value, {}) is None or "sameAs" in people.get(value, {})
                    or "sameAs" in rule):
                raise ValueError("Invalid merge")
            # An explicit, directly confirmed pair may reverse a prior rejection.
            # An unrelated group operation cannot do so on behalf of either member.
            apart.discard(pair(key, value))
            for conflict in apart:
                a, b = conflict[:64], conflict[64:]
                if a in accounts and b in accounts:
                    roots = {(people.get(person) or {}).get("sameAs", person) for person in (a, b)}
                    if roots == {key, value}:
                        raise SeparationConflict()
            # Keep a single hop even when a previously reviewed group is joined.
            for child, link in people.items():
                if link and link.get("sameAs") == key:
                    if child not in accounts:
                        raise ValueError("Unavailable group member")
                    people[child] = dict(link, sameAs=value)
            people[key] = dict(rule, sameAs=value)
        elif operation == "rename" and "sameAs" not in rule and _label(value):
            people[key] = {"title": value}
        elif operation == "reset" and "title" in rule:
            del people[key]
        else:
            raise ValueError("Invalid correction")
    if (people == before.get("people", {}) and projects == before.get("projects", {})
            and apart == set(before.get("apart", []))):
        return rules
    return dict(version=1, people=people, projects=projects, apart=sorted(apart), undo=before)


def review(support, index, stamp, request, current):
    if not index.is_file() or index.is_symlink() or request.get("id") != stamp:
        return dict(status="changed")
    command = request.get("attribution") or {}
    with closing(readonly(index)) as db:
        db.execute("begin")
        if db.execute("select stamp from state").fetchone()[0] != stamp:
            return dict(status="changed")
        state = snapshot(support)
        own = defaultdict(list)
        accounts = _accounts(db, state=state, own=own)
        # Validate the selected and previously edited ids, independently of
        # the requested page. Opening the editor need not load the whole archive.
        with locked(support) if command.get("operation") else nullcontext() as directory:
            rules = load(support) or {"version": 1}
            keys = rules.get("projects", {}).keys() | rules.get("undo", {}).get("projects", {}).keys()
            selected = command.get("ids")
            if isinstance(selected, list) and len(selected) <= 200:
                keys.update(k for k in selected if isinstance(k, str))
            events = {e["id"] for _, e in _passages(db, keys)}
            if directory is not None:
                if command.get("revision") != _revision(rules, state):
                    return dict(status="changed")
                if not current() or snapshot(support) != state:
                    return dict(status="changed")
                try:
                    if command["operation"] in ("importFeishu", "removeFeishu"):
                        update_import(directory, command["operation"], command.get("value"))
                        state = snapshot(support)
                        own = defaultdict(list)
                        accounts = _accounts(db, state=state, own=own)
                    else:
                        updated = _edit(rules, command, accounts, events)
                        write_locked(directory, _encode(updated).encode())
                        rules = updated
                except SeparationConflict:
                    return dict(status="conflict")
                except (ValueError, KeyError, TypeError, AttributeError, OverflowError):
                    return dict(status="invalid")

        projects = rules.get("projects", {})
        term = request.get("query", "").strip().casefold()
        labels = {projects[key] for key in events if projects.get(key)}
        offset = max(0, int(request.get("offset", 0)))

        def matches(key, name, quote):
            return term in " ".join((projects.get(key) or "", name, quote)).casefold()

        passages = []
        for _, e in _passages(db, offset=offset, match=matches if term else None):
            key = e["id"]
            label = projects.get(key)
            passages.append(dict(e, project=label, excluded=key in projects and label is None))
    profiles = describe(_people(accounts, rules.get("people", {})), accounts, own, rules.get("apart", []))
    if snapshot(support) != state:
        return dict(status="changed")
    return dict(status="ready", stamp=stamp, attribution=dict(
        importedFeishu="FeishuImport" in state,
        revision=_revision(rules, state), canUndo=_undoable(rules, accounts, events),
        **profiles, labels=sorted(labels),
        passages=passages[:100], more=len(passages) > 100))


def grouped_projects(db, events, rules, request):
    """Group only marked evidence. Unmarked sentences retain the normal discovery path."""
    passages, occurrences = {}, defaultdict(list)
    for pos, e in _passages(db, rules):
        passages[e["id"]] = e
        occurrences[e["source"], e["at"]].append((pos, e["quote"]))

    def corrected(e):
        return any(e["absolute"] >= pos and quote.startswith(e["quote"], e["absolute"] - pos)
                   for pos, quote in occurrences.get((e["source"], e["at"]), ()))

    remaining = (e for e in events if not corrected(e))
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


def _local_steps(db, accounts, visible, aliases):
    """Join ephemeral local identities only for the Mac person list, never general search."""
    db.execute("create table redirects(id text primary key, target text)")
    existing = set(db.execute("select story,source from main.steps"))
    unverified = {key for key, in db.execute("select id from main.stories")}
    db.execute("create table originals(id text primary key,name,title,original)")
    for key, person in visible.items():
        target = "person:" + person["parent"][:44]
        if target in unverified:
            continue
        db.execute("insert into redirects values(?,?)", ("person:" + key[:44], target))
        for event in accounts[key]:
            source, alias = event["source"], event["alias"]
            aliases[target][key].add(alias)
            if event.get("previousAlias"):
                aliases[target][key].add(event["previousAlias"])
            if (target, source) in existing:
                continue
            if source.startswith("contact:"):
                db.execute("insert into main.originals values(?,?,?,null)", (source, event["name"], alias))
            db.execute("insert into main.steps values(?,?, '',?,?, '',null,?)",
                       (target, event["at"], event["quote"], source, alias))
    # A person query needs only source headers. Never copy chat bodies into the index.
    db.execute("""insert into main.originals select o.id,o.name,o.title,o.original from
                  (select distinct source from main.steps) p cross join snapshot.originals o on o.id=p.source""")


def person_index(path, stamp, local=None):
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
        accounts = _accounts(db, state=local)
        if not accounts and local is None:
            return db
        # Do not migrate a legacy identity just because the editor was opened.
        if local is None and not rules and not db.execute("""
            select 1 from snapshot.stories s join attribution_contacts c
                on s.id='person:' || substr(c.account,1,44) where s.kind='person' limit 1
        """).fetchone():
            return db
        # Keep temporary copies limited to people. All other tables, including
        # originals and state, resolve to the attached read-only edition.
        visible = {p["id"]: p for p in _people(accounts, rules)}
        if any(r[1] == "kind" for r in db.execute("pragma snapshot.table_info(stories)")):
            db.execute("create table stories as select * from snapshot.stories where kind='person'")
            db.execute("""create table steps as select p.* from main.stories s
                          cross join snapshot.steps p on s.id=p.story order by p.rowid""")
        else:
            db.execute("create table stories(id,kind,title,summary,names,at,amount,mixed)")
            db.execute("create table steps(story,at,phase,body,source,locator,child,head)")
        db.execute("create unique index directory_people on stories(id)")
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
        aliases = defaultdict(lambda: defaultdict(set))
        for key, account, alias in db.execute("""
            select p.story,c.account,c.alias from main.steps p join attribution_contacts c on p.source=c.source
        """):
            aliases[key][account].add(alias)
        if local is not None:
            _local_steps(db, accounts, visible, aliases)
        for key, at, count in db.execute("""
            select p.story,max(p.at),count(distinct p.source) from main.steps p
            left join main.stories s on p.story=s.id where s.id is null group by p.story
        """).fetchall():
            target = targets[key]
            summary = "\n".join(accounts[account][0]["name"] + " · " + account[:8] + " · " + "、".join(sorted(labels))
                                for account, labels in sorted(aliases[key].items()))
            db.execute("insert into main.stories values(?,?,?,?,?,?,?,?)",
                       (key, "person", visible[target]["title"], summary, "直接对话", at, count, 0))
        db.execute("pragma query_only=on")
        return db
    except BaseException:
        db.close()
        raise
