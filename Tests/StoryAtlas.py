"""Exercise the installed formal reader contract with fictional, mutable originals."""

from collections import Counter
from contextlib import closing
from pathlib import Path
from unittest.mock import patch
import sys
import json
import sqlite3
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
from story_atlas import publish, read
from story_sources import group_speakers, inputs
import stories


def check_owner(base):
    account = "a" * 64
    library = ("Hi", base / account / "Kristal", {"visible"})
    def message(name, role="user", key=account[:32], **extra):
        return dict(role=role, sender=dict(name=name, id=key), content=[dict(text="raw chat")], **extra)

    def conversation(thread, *messages):
        return dict(kind="conversation", subtype="chat.im", thread_id=thread, payload=dict(messages=list(messages)))

    data = [
        conversation("hidden", message("Excluded")),
        conversation("visible", message("Other", "participant"), message("Mismatch", key="wrong"),
                     message("Private", withheld=True), message("  River  Lee  ")),
    ]
    def profile():
        return stories.dispatch(base, base, base, None, dict(action="profile"))
    with patch("story_sources.libraries", return_value=[library]), \
            patch("story_sources.original_items", return_value=data):
        assert profile() == dict(status="ready", displayName="River Lee")
        data[1]["payload"]["messages"].append(message("Conflicting"))
        assert not profile().get("displayName")
        data.pop()
        assert not profile().get("displayName")
    with patch("stories.signature", side_effect=["a", "b"]), \
            patch("story_sources.libraries", return_value=[library]), \
            patch("story_sources.original_items", return_value=[conversation("visible", message("Old"))]):
        assert profile() == dict(status="changed")
    with patch("story_sources.libraries", return_value=[]):
        assert not profile().get("displayName")


def check_display_names():
    def turn(role, name, **extra):
        return dict(id=name, role=role, at="2025-03-02T08:30:00Z", sender=dict(name=name, id="private"),
                    content=[dict(text="Message")], **extra)

    def item(thread, chat_type):
        messages = [turn("user", "Owner"), turn("participant", "Secret", withheld=True),
                    turn("participant", " June  Smith "), turn("system", "System")]
        return dict(thread_id=thread, external_id=thread, item_id=thread, version=1, kind="conversation",
                    occurred_at="2025-03-02T08:30:00Z", subtype="chat.im",
                    payload=dict(context_info=dict(chat_type=chat_type), messages=messages))

    rows = [item("group", 2), item("excluded", "2"), item("direct", "1")]
    with patch("story_sources.libraries", return_value=[("Hi", None, {"group", "direct"})]), \
            patch("story_sources.original_items", return_value=rows):
        group, direct = inputs(None, None, Counter())
    assert group["text"] == direct["text"] and group["text"].count("Message") == 2
    assert group["phone_speakers"] == {group["text"].index("\n") + 1: "June Smith"}
    assert not direct["phone_speakers"]
    assert all(name not in json.dumps(group) for name in ["private", "Secret", "Owner", "System"])


def check_window(path):
    with closing(sqlite3.connect(path)) as db, db:
        db.executescript("""
            update stories set summary='Whole voyage' where id='thread:ferry';
            update steps set body='Boarding' where story='thread:ferry' and at=1;
            update steps set body='Landing' where story='thread:ferry' and at=2;
            insert into stories values('thread:other','thread','Other','Whole voyage','Hi',99,1,0);
            insert into steps select 'thread:other',1.5,phase,'Unrelated',source,locator,null,'Other'
                from steps where story='goal:ferry';
        """)

    def listing(**params):
        return read(path, "a", dict(action="list", **params))["items"]

    def detail(key="thread:ferry", mode=0, **params):
        return read(path, "a", dict(action="detail", mode=mode, id=key, **params))

    interval = dict(start=1, end=2)
    rows = listing(**interval)
    assert [(r["id"], r["at"]) for r in rows] == [("thread:other", 1.5), ("thread:ferry", 1)]
    assert all(not r["summary"] and r["amount"] == 1 for r in rows)
    assert rows[1]["names"] == "Sayver"
    assert listing(offset=1, **interval) == rows[1:]
    assert listing(mode=7, **interval) == rows[1:]
    assert listing(query="FERRY", **interval) == rows[1:]
    assert listing(query="boarding", **interval) == rows[1:]
    assert not listing(query="landing", **interval)
    assert not listing(query="Whole voyage", **interval)
    assert listing(query="landing", start=2)[0]["at"] == 2
    assert not listing(end=1) and not listing(start=2, end=2)
    assert [x["body"] for x in detail(**interval)["steps"]] == ["Boarding"]
    assert [x["body"] for x in detail(start=2, newest=True)["steps"]] == ["Landing"]
    assert not detail(end=1)["steps"]

    # A goal cites the second matter at t=1, the thread records its completion at t=2.
    assert not detail(**interval)["linked"]
    assert not detail(start=2)["linked"]
    assert not detail("goal:ferry", 3, **interval)["linked"]
    linked, = detail(start=1, end=3)["linked"]
    assert linked["id"] == "goal:ferry" and linked["at"] == 1 and not linked["summary"]
    reverse, = detail("goal:ferry", 3, start=1, end=3)["linked"]
    assert reverse["id"] == "thread:ferry" and reverse["at"] == 2 and not reverse["summary"]


def check_linked(path):
    def detail(key, mode, offset=0, **options):
        return read(path, "a", dict(action="detail", id=key, mode=mode, offset=offset, **options))

    thread = detail("thread:ferry", 0)
    assert [s["child"] for s in thread["steps"]] == ["matter:s0", "matter:s1"]
    newest = detail("thread:ferry", 0, newest=True)
    assert newest["steps"] == thread["steps"][::-1]
    assert detail("thread:ferry", 0, 1, newest=True)["steps"] == newest["steps"][1:]
    assert detail("thread:ferry", 0, newest="true")["steps"] == thread["steps"]
    goal, = read(path, "a", dict(action="list", mode=3))["items"]
    assert thread["linked"] == [dict(goal, kind="goal")]
    assert detail("thread:ferry", 7)["linked"] == thread["linked"]
    reverse = detail("goal:ferry", 3)["linked"]
    assert [(row["kind"], row["id"]) for row in reverse] == [("thread", "thread:ferry")]
    assert "private goal quote" not in json.dumps(thread)
    assert "linked" not in detail("thread:ferry", 0, 1)
    assert not detail("matter:s1", 1).get("linked")

    # All entries share the same title and source. Only an exact, nonempty matter ID counts.
    with closing(sqlite3.connect(path)) as db, db:
        def step(key, child):
            db.execute("""insert into steps
                select ?,at,phase,body,source,locator,?,head from steps where story='goal:ferry'""",
                (key, child))

        # Push the only shared matter past the first 40 rows, with tied timestamps.
        for child in ["", None] * 20:
            step("thread:ferry", child)
        for number, child in enumerate(["matter:s1"] * 8 + ["matter:other", "", None]):
            key = "goal:" + str(number)
            db.execute("""insert into stories
                select ?,kind,title,summary,names,?,amount,mixed from stories where id='goal:ferry'""",
                (key, 10 + number))
            step(key, child)
            step(key, child)
    first = detail("thread:ferry", 0)
    last = detail("thread:ferry", 0, 40)
    assert first["more"] and not last["more"] and "linked" not in last
    assert all(row["child"] != "matter:s1" for row in first["steps"])
    descending = detail("thread:ferry", 0, newest=True)["steps"]
    descending += detail("thread:ferry", 0, 40, newest=True)["steps"]
    assert descending == (first["steps"] + last["steps"])[::-1]
    assert [item["id"] for item in first["linked"]] == [
        "goal:7", "goal:6", "goal:5", "goal:4", "goal:3", "goal:2"
    ]

    # Early publications without matter IDs still expose their original steps.
    with closing(sqlite3.connect(path)) as db, db:
        db.executescript("""
            create table legacy as select story,at,phase,body,source,locator from steps;
            drop table steps;
            alter table legacy rename to steps;
        """)
    legacy = detail("goal:ferry", 3)
    assert len(legacy["steps"]) == 1 and not legacy.get("linked")


def check(base):
    atlas = base / "atlas.db"
    output = base / "atlas.sqlite3"
    db = sqlite3.connect(atlas)
    db.executescript("""
    create table kristal_items(item_id,metadata,owner_app_id,visibility,user_id,account_domain);
    create table kristal_memories(unit,level,end_ms,data,user_id,account_domain,memory_type);
    create table timem_review(segment_id,start_ms,end_ms,title,summary,quote,phase);
    create table kristal_segment_sources(segment_id,item_id);
    """)
    rows = []

    def card(kind, unit, ids, **props):
        a = dict(title="Ferry route", summary="Retimed after the storm", **props)
        data = dict(hits=[dict(segments=ids)], interpretation=a)
        db.execute(
            "insert into kristal_memories values (?,?,?,?, 'local','default','timem')",
            (unit, kind, 3000, json.dumps(data)),
        )

    for i, name in enumerate(["Sayver", "Hi"]):
        sid = "s" + str(i)
        item = "i" + str(i)
        meta = dict(
            library=name,
            item=item,
            version=1,
            subtype="doc",
            title="Ferry",
            original=None,
        )
        rows.append(
            dict(
                origin=meta,
                external=item,
                sub="doc",
                at="2025-03-02T08:30:00Z",
                text="Meet on Dock 4",
                turns=[],
            )
        )
        db.execute(
            "insert into kristal_items values(?,?,'personos','app','local','default')",
            (item, json.dumps(meta)),
        )
        db.execute(
            "insert into timem_review values(?,?,?,'Ferry','Postponed','Dock 4','discussion')",
            (sid, 1000 * i, 1000 * i + 1000),
        )
        db.execute("insert into kristal_segment_sources values(?,?)", (sid, item))
        card("matter", "matter:" + sid, [sid], focus=[sid], refs=[sid])
    card("thread", "thread:ferry", ["s0", "s1"], steps=["matter:s0", "matter:s1"])
    card("goal", "goal:ferry", ["s1"], steps=["matter:s1"],
         claims=[dict(sid="s1", child="matter:s1", quote="private goal quote")])
    card("session", "session:ferry", ["s0"])
    card("video", "video:ferry", ["s0"])
    db.commit()
    db.close()
    rows[1]["phone_speakers"] = {0: "June", 11: "Sam"}
    stats = publish(output, base, "a", rows)
    assert stats["mixed"] == 1
    def question(**options):
        return stories.question_memories(output, "a", dict(action="question", **options), formal=True)

    assert {x["kind"] for x in question(query="STORM")["items"]} == {"thread", "goal", "matter"}
    assert not question(query="Dock")["items"]  # Raw chat text isn't a question memory.
    assert not question(query="unrelated")["items"]
    assert [i["id"] for i in question(mode=3)["items"]] == ["goal:ferry"]
    assert [i["id"] for i in question(mode=0)["items"]] == ["thread:ferry"]
    assert not question(mode=0, excluded=["Hi"])["items"]
    assert not question(mode=0, id="thread:ferry", excluded=["Sayver"])["items"]
    assert not question(mode=0, id="session:ferry")["items"]
    assert "private goal quote" not in json.dumps(question(query="Ferry"))
    assert stories.question_memories(output, "old", dict(action="question"), formal=True) is None
    with patch("stories.signature", side_effect=["a", "b"]), \
            patch("stories.question_memories", return_value=question(query="STORM")):
        result = stories.dispatch(base, base, base, None, dict(action="question", query="STORM"))
        assert result == dict(status="changed")
    phone = read(output, "a", dict(action="phone_library", mode=2))["items"]
    assert phone[1]["speakerNames"] == {"0": "June", "11": "Sam"}
    assert "speakerNames" not in phone[0]
    assert "speakerNames" not in read(output, "a", dict(action="library", mode=2))["items"][1]
    assert read(output, "old", dict(action="phone_library", mode=2)) is None
    assert read(output, "a", dict(action="library", mode=2, query="Dock"))["items"][0]["summary"] == "Meet on Dock 4"
    assert not read(output, "a", dict(action="library", mode=2, query="missing"))["items"]
    assert read(output, "b", dict(action="library", mode=2)) is None
    for mode, key in [(0, "thread"), (7, "thread"), (5, "video"), (8, "session")]:
        request = dict(action="phone_threads" if key == "thread" else "facet", mode=mode, query="Ferry")
        (row,) = read(output, "a", request)["items"]
        assert row["id"] == key + ":ferry" and "storm" in row["summary"]
        assert read(output, "a", dict(request, offset=1))["items"] == []
    request = dict(action="phone_originals", mode=2, query="Dock", excluded=[])
    assert len(read(output, "a", request)["items"]) == 2
    assert read(output, "b", request) is None
    assert read(output, "a", dict(action="list", mode=7))["items"][0]["amount"] == 2
    check_window(output)
    check_linked(output)
    assert read(output, "b", dict(action="status")) is None
    rows[0]["origin"]["version"] = 2
    stats = publish(output, base, "b", rows)
    assert stats["matter"] == 1 and stats["mixed"] == 0 and stats["stories"] == 0
    assert read(output, "a", dict(action="detail", id="goal:ferry", mode=3)) is None
    remaining = read(output, "b", dict(action="detail", id="goal:ferry", mode=3))
    assert remaining["steps"] and not remaining["linked"]
    for mode in (0, 5, 7, 8):
        assert not read(output, "b", dict(action="list", mode=mode))["items"]
    assert not read(output, "b", dict(action="detail", id="thread:ferry", mode=0))[
        "steps"
    ]
    turns = [
        dict(at="2025-03-02T08:30:00Z", role="user", text="船🚢\n" * 3000, speaker="Owner"),
        dict(at="2025-03-02T08:31:00Z", role="participant", text="Dock seven", speaker="June"),
        dict(at="2025-03-02T08:32:00Z", role="participant", text="👍", speaker="Sam"),
    ]
    text = "\n".join("{at} {role} {text}".format(**turn) for turn in turns)
    clipped = dict(rows[1], text=text, phone_speakers=group_speakers(turns))
    publish(output, base, "long", [clipped])
    assert not read(output, "long", dict(action="phone_library", mode=2))["items"][0]["speakerNames"]
    hit, = read(output, "long", dict(action="phone_library", mode=2, query="Dock seven"))["items"]
    assert hit["speakerNames"] == {str(hit["summary"].index(t["at"])): t["speaker"] for t in turns[1:]}
    stats = publish(output, base, "c", rows[:1])
    assert stats["segments"] == 0 and stats["stories"] == 0
    assert all("speakerNames" not in r for r in read(output, "c", dict(action="phone_library", mode=2))["items"])
    print("TiMem OK: formal reader, mixed evidence, revision and withdrawal")


with tempfile.TemporaryDirectory() as tmp:
    check_owner(Path(tmp))
    check_display_names()
    check(Path(tmp))
