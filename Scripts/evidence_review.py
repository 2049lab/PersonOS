"""Read-only retrieval experiment against a fully visible local publication.

See docs/evidence-review.md. Never open a writeable SDK or load a model.
"""

from __future__ import annotations

import argparse
import collections
import difflib
import json
import math
import re
import sys
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace

SUPPORT = Path.home() / "Library/Application Support/PersonOS"
PRODUCTION = SUPPORT / "TiMem/production"
INDEX = SUPPORT / "TiMem/engine/atlas.sqlite3"
SITE = SUPPORT / "Runtime/timem-production/site"
sys.path.insert(0, str(SITE))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))

from story_atlas import revision
from story_sources import digest, readonly, signature
from timem.retrieval import tokens


def check_scope(expected, actual, visible, total):
    if not expected or actual != expected or visible != total:
        raise PermissionError(
            "The current publication is not fully visible. Review paused."
        )


def current():
    edition = revision(PRODUCTION)
    if not edition or not INDEX.is_file() or INDEX.is_symlink():
        raise FileNotFoundError("No formal publication")
    return digest(
        signature(SUPPORT, Path.home() / ".kristal", Path.home() / "Pictures/PersonOS")
        + edition
    )


def verify_quote(text, span, quote):
    return bool(
        quote
        and isinstance(span, list)
        and len(span) == 2
        and all(isinstance(x, int) for x in span)
        and 0 <= span[0] < span[1] <= len(text)
        and text[slice(*span)] == quote
    )


def first_rank(ids, target):
    return next((i for i, sid in enumerate(ids, 1) if sid in target), None)


class Search:
    """Build disposable postings for only the requested words."""

    def __init__(self, questions, rows):
        wanted = {term for q in questions for term in tokens(q)}
        self.index = {term: [] for term in wanted}
        self.ends = {}
        self.raw_terms = {}
        self.summary_terms = {}
        self.summaries = {}
        for sid, summary, raw, end in rows:
            self.ends[sid] = end
            self.summaries[sid] = summary
            if not wanted:
                continue
            a = wanted.intersection(tokens(summary))
            b = wanted.intersection(tokens(raw))
            self.summary_terms[sid] = a
            self.raw_terms[sid] = b
            for term in a | b:
                self.index[term].append((sid, term in a and term in b))

    def rank(self, question):
        scores = collections.Counter()
        for term in tokens(question):
            hits = self.index.get(term, ())
            weight = math.log((1 + len(self.ends)) / (1 + len(hits))) + 1
            for sid, both in hits:
                scores[sid] += weight * (1.1 if both else 1)
        return sorted(scores, key=lambda sid: (-scores[sid], -self.ends[sid], sid))


def anchors(text):
    return set(re.findall(r"(?=([一-龥]{4}))", text)) | set(
        re.findall(r"(?<![a-z0-9])[a-z][a-z0-9]{3,}(?![a-z0-9])", text.casefold())
    )


def follow(goal, search):
    title, at, existing = goal
    words = set(tokens(title))
    phrases = anchors(title)
    horizon = 14 * 86_400_000
    found = []
    for sid in search.rank(title):
        if sid in existing or not at < search.ends[sid] <= at + horizon:
            continue
        match = words & search.summary_terms[sid]
        if len(match) >= 2 and any(
            len(search.index[w]) < len(search.ends) * 0.01 for w in match
        ):
            if phrases.isdisjoint(anchors(search.summaries[sid])):
                continue
            found.append(sid)
            if len(found) == 3:
                break
    return found


def follow_goals(goals, records, leaves, segments):
    search = Search(
        [title for title, _, _ in goals],
        (
            (leaves[r.memory_id], r.data["hits"][0]["text"], "", r.start_at)
            for r in records
            if r.level == "segment"
        ),
    )
    results = []
    for goal in goals:
        candidates = follow(goal, search)
        if candidates:
            results.append(
                dict(
                    goal=goal[0],
                    possible_updates=[
                        {
                            key: segments[sid][key]
                            for key in ("title", "day", "source", "fingerprint")
                        }
                        for sid in candidates
                    ],
                )
            )
    return results


def overlap_count(rows):
    window = collections.deque()
    count = 0
    for start, end, origin, text in sorted(rows):
        body = re.sub(r"^\[.*?\] .*? \| ", "", text, flags=re.M)
        body = re.sub("[^一-龥a-z0-9]", "", body.lower())
        if len(body) < 30:
            continue
        while window and start - window[0][0] > 1500:
            window.popleft()
        for _, prev_end, prev, other in window:
            if prev == origin or min(end, prev_end) - start < 10000:
                continue
            matcher = difflib.SequenceMatcher(None, other, body, autojunk=False)
            matched = sum(block.size for block in matcher.get_matching_blocks())
            if matched / min(len(other), len(body)) >= 0.8:
                count += 1
        window.append((start, end, origin, body))
    return count


def combine(question, leaves, evidence, search, summary):
    """Reserve one place for a missing clue without counting a segment twice."""
    if not evidence or evidence[0] in leaves[:5]:
        return leaves
    extra = evidence[0]
    uncovered = set(tokens(question)).intersection(search.raw_terms[extra])
    for sid in leaves[:5]:
        uncovered.difference_update(summary[sid])
    if not uncovered:
        return leaves
    return leaves[:4] + [extra] + [sid for sid in leaves[4:] if sid != extra]


class Replay:
    """Read port for the production facet on pre-scoped, unbounded-time inputs."""

    def __init__(self, records):
        from timem_kristal.semantic import SemanticModel

        self.model = SemanticModel(None)
        self.records = records
        self.labels = {r.label for r in records}

    def by_time(self, key, facet, labels, lo, hi, levels, limit, exclude):
        if key != ("default", "local") or facet != "timem" or lo or hi:
            raise ValueError("Unsupported replay")
        skip = set(exclude)
        page = []
        for r in self.records:
            if r.memory_id not in skip and r.level in levels and r.label in labels:
                page.append(r)
                if len(page) == limit:
                    break
        return page

    def rank(self, question):
        query = SimpleNamespace(
            query=question,
            key=("default", "local"),
            time_lo=None,
            time_hi=None,
            limit=len(self.records),
        )
        scope = SimpleNamespace(label_ids=self.labels, exclude=())
        return [c.memory_id for c in self.model.recall(query, scope, self)]


def load_publication(db, stats, cards):
    total = db.execute("select count(*) from kristal_segments").fetchone()[0]
    if stats["segments"] != total:
        raise PermissionError("The publication is only partially visible")
    if db.execute("select 1 from kristal_permissions limit 1").fetchone():
        raise PermissionError("Custom permissions require a new scope review")
    segments = {}
    sources = collections.Counter()
    phases = collections.Counter()
    verified = 0
    for sid, text, day, title, metadata, phase, quote, span in db.execute("""
        select s.segment_id,s.text,s.local_day,s.title,i.metadata,r.phase,r.quote,r.span
        from kristal_segments s join timem_review r using(segment_id)
        join kristal_segment_sources l using(segment_id) cross join kristal_items i on i.item_id=l.item_id
        where s.account_domain='default' and s.user_id='local' and s.owner_app_id='personos'
        and s.superseded=0 and s.visibility='app' and i.account_domain='default'
        and i.user_id='local' and i.owner_app_id='personos' and i.visibility='app'"""):
        if sid in segments:
            raise ValueError("Expected a single origin per segment")
        lib = json.loads(metadata)["library"]
        sources[lib] += 1
        phases[phase] += 1
        verified += verify_quote(text, json.loads(span), quote)
        segments[sid] = dict(
            day=day, source=lib, title=title, raw=text, fingerprint=digest(text)
        )
    if len(segments) != total:
        raise PermissionError("Incomplete segment scope")
    records, leaves = [], {}
    linked = collections.defaultdict(set)
    for mid, label, level, unit, start, end, value in db.execute("""
        select memory_id,label_id,level,unit,start_ms,end_ms,json_extract(data,'$.hits')
        from kristal_memories where account_domain='default' and user_id='local'
        and memory_type='timem' order by end_ms desc,memory_id desc"""):
        if level != "segment" and unit not in cards:
            continue
        hits = json.loads(value)
        (hit,) = hits
        refs = set(hit["segments"])
        if not refs or not refs.issubset(segments):
            raise PermissionError("Missing evidence")
        if level == "segment":
            (sid,) = refs
            leaves[mid] = sid
        else:
            linked[level].update(refs)
        records.append(
            SimpleNamespace(
                memory_id=mid,
                label=label,
                level=level,
                data={"hits": hits},
                start_at=start,
                end_at=end,
            )
        )
    if set(leaves.values()) != segments.keys() or len(leaves) != total:
        raise ValueError("Expected one leaf per segment")
    audit = dict(
        segments=total,
        verified_quotes=verified,
        sources=dict(sources),
        phases=dict(phases),
        linked={k: len(v) for k, v in linked.items()},
        segment_only=total - len(set().union(*linked.values())),
    )
    audit["overlap_pairs"] = overlap_count(
        db.execute("""
        select start_ms,end_ms,observation_id,text from kristal_segments
        where subtype='transcript.ambient' and account_domain='default'
        and user_id='local' and owner_app_id='personos' and superseded=0""")
    )
    return segments, records, leaves, audit


def evaluate(segments, records, leaves, cases, question):
    search = Search(
        [question] if question else [c["question"] for c in cases],
        (
            (
                leaves[r.memory_id],
                r.data["hits"][0]["text"],
                segments[leaves[r.memory_id]]["raw"],
                r.end_at,
            )
            for r in records
            if r.level == "segment"
        ),
    )
    replay = Replay(records)
    if question:
        leaf = [leaves[i] for i in replay.rank(question) if i in leaves]
        evidence = search.rank(question)
        combined = combine(question, leaf, evidence, search, search.summary_terms)

        def titles(order):
            return [
                {k: v for k, v in segments[sid].items() if k != "raw"}
                for sid in order[:5]
            ]

        return dict(combined=titles(combined), evidence=titles(evidence))
    refs = {r.memory_id: set(r.data["hits"][0]["segments"]) for r in records}
    results = []
    for case in cases:
        q = case["question"]
        targets = set(case["targets"])
        gold = {sid for sid, s in segments.items() if s["fingerprint"] in targets}
        if not targets or {segments[sid]["fingerprint"] for sid in gold} != targets:
            results.append(dict(group=case["group"], missing=True))
            continue
        mids = replay.rank(q)
        leaf = [leaves[i] for i in mids if i in leaves]
        evidence = search.rank(q)
        combined = combine(q, leaf, evidence, search, search.summary_terms)
        results.append(
            dict(
                group=case["group"],
                native=first_rank((leaves.get(i) for i in mids), gold),
                native_link=next(
                    (n for n, i in enumerate(mids, 1) if refs[i] & gold), None
                ),
                leaf=first_rank(leaf, gold),
                evidence=first_rank(evidence, gold),
                combined=first_rank(combined, gold),
            )
        )
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--cases", type=Path)
    group.add_argument("--query")
    group.add_argument("--follow", action="store_true")
    opts = parser.parse_args()
    cases = json.loads(opts.cases.read_text()) if opts.cases else []
    stamp = current()
    with closing(readonly(INDEX)) as index:
        saved, raw = index.execute("select stamp,stats from state").fetchone()
        stats = json.loads(raw)
        check_scope(saved, stamp, stats.get("formal"), 1)
        cards = {
            i for (i,) in index.execute("select id from stories where kind!='video'")
        }
        goal_dates = {
            key: (title, round(at * 1000))
            for key, title, at in index.execute(
                "select id,title,at from stories where kind='goal' order by at desc,id"
            )
        }
        goals = index.execute("""
            select count(*),sum(instr(o.body,substr(e.body,2,length(e.body)-2))>0)
            from steps e join stories s on s.id=e.story join originals o on o.id=e.source
            where s.kind='goal'""").fetchone()
    with closing(readonly(PRODUCTION / "atlas.db")) as db:
        db.execute("begin")
        segments, records, leaves, report = load_publication(db, stats, cards)
    report.update(
        goal_quotes=goals[0],
        goal_quotes_found=goals[1],
        items=stats["total"],
        modeled_items=stats["native"],
        threads=stats["thread"],
        mixed=stats["mixed"],
    )
    if opts.follow:
        references = {
            r.data["hits"][0]["id"]: set(r.data["hits"][0]["segments"])
            for r in records
            if r.level == "goal"
        }
        report["candidates"] = follow_goals(
            [(*date, references[key]) for key, date in goal_dates.items()],
            records,
            leaves,
            segments,
        )
    if cases or opts.query:
        report["results"] = evaluate(segments, records, leaves, cases, opts.query)
    check_scope(stamp, current(), stats["segments"], len(segments))
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
