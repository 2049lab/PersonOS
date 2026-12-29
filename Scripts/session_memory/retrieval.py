"""Read the combined L2 format through TiMem, including evidence-only matches."""

from __future__ import annotations

from datetime import datetime

CHANNEL = "readings"


def parts(row):
    yield dict(
        kind="摘要",
        text=row["title"] + "\n" + row["summary"],
        refs=row["summary_refs"],
        path="$.summary",
    )
    for i, c in enumerate(row["claims"]):
        yield dict(
            kind=c.get("basis", "材料陈述"),
            text=c["about"] + " · " + c["text"],
            refs=c["refs"],
            path=f"$.claims[{i}]",
        )
    for i, s in enumerate(row["signals"]):
        yield dict(
            kind="回读问题",
            text=s["question"] + "\n" + s["why"],
            refs=s["refs"],
            path=f"$.signals[{i}]",
        )
    for name, text in row["evidence"].items():
        if text.strip():
            yield dict(kind="引文", path=f"$.evidence.{name}", text=text, refs=[name])


def search(rows, term):
    from timem import Change, Finding, Memory, Stream

    def findings(event, context):
        for part in event.data["parts"]:
            yield Finding(part["text"], locator=part["path"])

    visible = {}
    changes = []
    for row in rows:
        sid = row["id"]
        if sid in visible:
            raise ValueError("Ambiguous material")
        visible[sid] = row
        dates = [datetime.fromisoformat(c["at"]) for c in row["citations"].values()]
        changes.append(
            Change(
                CHANNEL,
                sid,
                1,
                at=min(dates),
                end=max(dates),
                topic=sid,
                data=dict(parts=list(parts(row))),
            )
        )
    if not changes:
        return []
    results = {}
    with Memory(streams=[Stream(CHANNEL, processor=findings, limit=0)]) as mem:
        mem.ingest(changes)
        hits = mem.search(term, stream=CHANNEL, limit=25)
        links = [hit.link for hit in hits]
        if (
            not any(term.casefold() in h.text.casefold() for h in hits)
            and len({h.ref for h in hits}) < 3
        ):
            links.extend(
                p.link
                for p in mem.recall(
                    term, stream=CHANNEL, limit=12, budget=3200
                ).passages
            )
        for link in links:
            sid = link.ref.source
            if sid in results:
                continue
            match = mem.get(link.ref).data["parts"][link.part]
            results[sid] = dict(visible[sid], match=match)
            if len(results) == 10:
                break
    return list(results.values())
