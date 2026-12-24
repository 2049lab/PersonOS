import collections
import json

from memory_build import encode
from timem.production import validate


def grounded(s, ans):
    if len({s.text.strip(), ans["summary"].strip(), ans["memory"].strip()}) != 3:
        return False
    a, b = ans["span"]
    if ans["quote"] != s.text[a:b] or not ans["quote"].strip():
        return False
    if s.subtype == "agent.session" and ans["kind"] in {"intent", "action", "decision"}:
        cursor = 0
        for entry in s.entries:
            start = s.text.index(" | ", cursor) + 3
            cursor = start + len(entry["content"][0]["text"])
            if start <= a < b <= cursor:
                return entry.get("role") == "user"
        return False
    return True


def generate(build, segments, stage, workers, attempt=0):
    known = {
        sid: (fp, json.loads(raw))
        for sid, fp, raw in build.store.execute(
            "select id,hash,answer from results where stage in ('segment','agent','leaf','enriched','session_parts','threads','chapters','voice',?) order by ts",
            (stage,),
        )
    }
    pending = collections.defaultdict(list)
    by_id = {s.segment_id: s for s in segments}
    accepted = {}
    for s in segments:
        inp = build.prepare(s)
        obs = build.model.observation(inp)
        fp = obs.fingerprint(build.model.model)
        if obs.source in known and known[obs.source][0] == fp:
            value = known[obs.source][1]
            try:
                validate(obs, value, build.model.model)
                if grounded(s, value):
                    accepted[obs.source] = value
                    continue
            except ValueError:
                pass
        lib = build.info(s)["library"]
        pending[lib, s.subtype, s.label].append((obs.source, fp, lib, inp))
    if workers == 0 or not pending:
        return accepted
    todo = []
    for group in pending.values():
        buf = []
        size = 0
        for row in group:
            n = len(row[-1].primary[0].text)
            if buf and (
                len(buf) >= (11 if attempt == 0 else 6 if attempt == 1 else 1)
                or size + n > 16000
            ):
                todo.append(buf)
                buf = []
                size = 0
            buf.append(row)
            size += n
        if buf:
            todo.append(buf)
    print(stage, "batches", len(todo), "pending", sum(map(len, todo)))

    def infer(rows):
        drafts = build.model.generate_many(
            [r[-1] for r in rows], numbered=attempt % 2 == 1
        )
        out = {}
        for sid, draft in drafts.items():
            v = draft.data["interpretation"]
            if grounded(by_id[sid], v):
                out[sid] = v
        return out

    build.run(stage, todo, infer, workers)
    return generate(build, segments, stage, 0)


def finish(build, rows, stage, workers):
    accepted = {}
    for attempt in range(4):
        accepted = generate(build, rows, stage, workers, attempt)
        print(stage, "verified", len(accepted), "pending", len(rows) - len(accepted))
        if len(accepted) == len(rows):
            return accepted
        if (build.folder / (stage + ".pause")).exists():
            break
    return accepted


def audit_dialogues(build, rows, answers, workers):
    import hashlib

    from timem.production import REVIEW, evidence

    jobs = []
    for s in rows:
        sid = s.segment_id
        inp = build.prepare(s)
        text = inp.primary[0].text
        cursor = 0
        parts = []
        for e in s.entries:
            raw = e["content"][0]["text"]
            start = s.text.index(" | ", cursor) + 3
            if s.text[start : start + len(raw)] != raw:
                raise ValueError("Entry misalignment")
            parts.extend(
                (e["role"], start + a, start + b)
                for a, b in evidence(text[start : start + len(raw)])
            )
            cursor = start + len(raw)
        fp = hashlib.sha256(
            encode(
                [
                    build.model.observation(inp).fingerprint(build.model.model),
                    answers[sid],
                    parts,
                    REVIEW,
                ]
            ).encode()
        ).hexdigest()
        jobs.append((sid, fp, "PersonOS", (inp, answers[sid], parts)))
    cache = {}

    def todo():
        known = {
            i: (fp, json.loads(a))
            for i, fp, a in build.store.execute(
                "select id,hash,answer from results where stage='review'"
            )
        }
        out = []
        for job in jobs:
            i, fp = job[:2]
            if (
                i in known
                and known[i][0] == fp
                and known[i][1]["summary"] != known[i][1]["memory"]
            ):
                cache[i] = known[i][1]
            else:
                out.append(job)
        return out

    def infer(batch):
        return build.model.review_dialogues([r[-1] for r in batch], by_role=True)

    for max_rows in (6, 2, 1):
        pending = todo()
        if not workers or not pending:
            break
        buf = []
        size = 0
        batches = []
        for job in pending:
            n = len(job[-1][0].primary[0].text)
            if buf and (size + n > 17000 or len(buf) >= max_rows):
                batches.append(buf)
                buf = []
                size = 0
            buf.append(job)
            size += n
        if buf:
            batches.append(buf)
        print("review batches", len(batches))
        build.run("review", batches, infer, workers)
    if todo():
        raise ValueError("Incomplete role review")
    return cache


def verify_claims(build, reviewed, workers):
    import hashlib

    from timem.production import ATTRIBUTION

    jobs = []
    for sid, answer in reviewed.items():
        if answer["kind"] in {"action", "decision", "intent"}:
            fp = hashlib.sha256(encode([ATTRIBUTION, answer]).encode()).hexdigest()
            jobs.append((sid, fp, "PersonOS", answer))

    def pending():
        known = {
            i: (fp, json.loads(a))
            for i, fp, a in build.store.execute(
                "select id,hash,answer from results where stage='attribution'"
            )
        }
        todo = []
        for job in jobs:
            sid, fp = job[:2]
            if sid in known and known[sid][0] == fp:
                state = known[sid][1]
                reviewed[sid] = dict(
                    job[-1], kind=state["kind"], support=state["support"]
                )
            else:
                todo.append(job)
        return todo

    def classify(batch):
        return build.model.attribute([(i, a) for i, fp, lib, a in batch])

    for size in (10, 3, 1):
        work = pending()
        if not work or not workers:
            break
        build.run(
            "attribution",
            [work[i : i + size] for i in range(0, len(work), size)],
            classify,
            workers,
        )
    if pending():
        raise ValueError("Incomplete personal attribution")
