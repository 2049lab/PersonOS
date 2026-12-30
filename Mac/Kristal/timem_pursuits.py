"""Keep the question alive while its proposed answers change.

An append revisits open questions against their original evidence. Grouping
into transport packets is immaterial. See docs/pursuits.md.
"""

from __future__ import annotations

from dataclasses import dataclass, field
import re
import unicodedata

if __package__:
    from . import reflection as source
else:
    import timem_reflection as source

REVISION = "pursuits-4"
WINDOW = 16
BUDGET = 2000
CANDIDATES = 6
MIN_ANCHOR_SCORE = 8
RELATIONS = ("提出", "尝试", "约束", "修正", "反证", "延续")

_OBSERVE = (
    source._RULES
    + """
如果朋友问你这阵子“为什么花心思在这件事上”，从本人原话里选最值得追踪的1到2个具体追求。看清遇到什么困境，想要什么结果，试过哪些办法。优先长期心愿、产品选择、真实代价。区分想法与实际进展。跳过环境安装、临时排错、转发和他人交办。
新材料每条为[编号,日期,类型,原文]。question只写想实现的具体结果，what写这次具体想法或尝试，why仅逐字摘录本人原话中直接说明理由的短句，没说填空。每字段限45字。refs只列直接支持这件事的新材料编号，至少一句本人原话。relation选提出、尝试、约束。只输出JSON，无实质信息items为空数组。
{"items":[{"parent":0,"question":"","relation":"提出","what":"","why":"","refs":[1,2]}]}"""
)

_LINK = (
    source._RULES
    + """
只判断给出的一对材料是否在追求同一个具体结果。一个目的可能有不同手段。优先寻找同一件事情，同一个困境或想要的结果，不能因为共同领域、工具、技术或时间相邻就合并。候选与旧线索的标题是假设，直接查两端原话。不成立的联系直接省略。
只有一个新候选和一个旧问题。不要抄写原文编号。relation选尝试、约束、修正、反证、延续。只在明确推翻或改主意时用反证或修正。shared写两次尝试背后共同想达成的具体结果，去掉只适用于其中一次的手段和场景。如果说不出实质共同点就不关联。change用一句话说出新材料补充了什么，限40字。只输出JSON，没有实质联系则items为空数组。
{"items":[{"relation":"延续","shared":"","change":""}]}"""
)


def _windows(packets):
    """The last unfinished prompt is replaced on append. A calendar is never an identity."""
    events = {}
    for packet in packets:
        for event in packet:
            if event["kind"] not in (source.OWNER, source.CONTEXT):
                continue
            if events.setdefault(event["id"], event) != event:
                raise ValueError("Ambiguous event version")
    batch = []
    size = 0
    for event in sorted(events.values(), key=lambda e: (e["at"], e["id"])):
        if batch and (len(batch) == WINDOW or size + len(event["quote"]) > BUDGET):
            yield batch
            batch, size = [], 0
        batch.append(event)
        size += len(event["quote"])
    if batch:
        yield batch


def work_count(packets):
    return sum(1 for _ in _windows(packets))


@dataclass
class _Pursuit:
    question: str
    root: dict
    latest: dict
    project: str = ""
    terms: set = field(default_factory=set)
    challenge: dict | None = None

    def witnesses(self):
        result = {}
        for event in (self.root, self.challenge, self.latest):
            if event:
                result[event["id"]] = event
        return list(result.values())

    def advance(self, card):
        fresh = [e for e in card["events"] if e["kind"] == source.OWNER]
        self.latest = fresh[-1]
        if card["relation"] in ("反证", "修正", "约束"):
            self.challenge = self.latest
        for event in fresh:
            self.terms.update(source._terms(event))


def _retrieve(tracks, events, projects):
    """Nominations are cheap. Only the model can propose continuity or dissent."""
    terms = set().union(*(source._terms(e) for e in events))

    def rank(pair):
        _, track = pair
        shared = terms & track.terms
        return sum(min(len(k), 7) for k in shared), track.latest["at"]

    eligible = (pair for pair in tracks.items() if pair[1].project in projects)
    return sorted(eligible, key=rank, reverse=True)[:CANDIDATES]


def _payload(batch, candidates):
    hints = []
    for n, (_, track) in enumerate(candidates, 1):
        hints.append(
            dict(
                n=n,
                question=track.question,
                evidence=[line[1:] for line in source._lines(track.witnesses())],
            )
        )
    return {"新材料": source._lines(batch), "旧线索": hints}


# Authorship proves who said the words. It does not prove participation.
_REPORTED = re.compile(
    r"转发|代发|据说|听说|有人说|说[：:]|引用|转述|如果|假如|假设|比如|要不要|能否|是否|[?？]|"
    r"没(?:有)?参与|未参与|不是我|我没有|并非我|不归我|[「“‘『\"]\s*我|"
    r"\b(?:if|might|would|could|never|didn't|not|forwarded|said)\b", re.I
)
_ACTION = re.compile(
    r"(?:^|[，。；！\s,;])(?:今天|昨天|最近|刚才|这周|目前|当时)?我(?:已经|已|刚刚?|今天|正在|最近|这周|又|在){0,3}"
    r"(?:负责|参与|加入|推进|完成|实现|交付|上线|发布|修复|验证|测试|搭建|开发|设计|重做|整理|做了|写了|试了|跑通|启动|维护|部署|提交)"
    r"|\bI (?:have |just )?(?:built|joined|shipped|completed|tested|implemented|worked on|am working on)\b", re.I
)
_INTENTION = re.compile(
    r"(?:^|[，。；！\s,;])(?:今天|最近|这周|目前|当时)?我(?:一直|今年|这周|今天|现在|最终|还是|已经)?"
    r"(?:决定|希望|计划|打算|准备|想(?:要|做|用|把|让|在|学|试|为|开发|实现|完成)|的目标是|要做|选择|需要)"
    r"|\b(?:my goal is|I (?:want to|plan to|hope to|intend to|decided to|will))\b", re.I
)
_PERFORMED = re.compile(
    r"(?:你|本人)(?:已(?:经)?|正在|亲自)?(?:参与|负责|主导|加入|完成|交付|实现|发布|上线|开发|修复|验证|测试|部署|提交)"
    r"|已(?:经)?(?:上线|完成|交付|发布)|\byou (?:have |just )?(?:built|shipped|joined|completed)\b", re.I
)
_NAMED = re.compile(
    r"[「《【]([^」》】\n]{2,24})[」》】]|"
    r"(?<![a-zA-Z0-9_-])([A-Z][A-Za-z0-9_-]{2,24}|[a-z]+[A-Z][a-zA-Z0-9_-]+)(?![a-zA-Z0-9_-])|"
    r"项目\s*([甲乙丙丁戊己庚辛壬癸]|[A-Za-z0-9_-]{1,24})|([甲乙丙丁戊己庚辛壬癸]|[a-zA-Z0-9_-]{1,24})\s*项目|"
    r"(?:参与|负责|推进|开发|实现|完成|设计|启动|维护|加入|测试|改进|为|在|把)了?([\u4e00-\u9fff]{2,8}?)项目"
)
_COMMON = set("api sdk url sql css html http json pdf prd ios macos app the for you how why what this that and our".split())


def _names(text):
    names = {next(value for value in match.groups() if value).casefold()
             for match in _NAMED.finditer(unicodedata.normalize("NFKC", text))}
    return names - _COMMON


def _attribution(record, batch, projects):
    """Only one independently grounded project may support an observation."""
    scopes, background, attested = set(), set(), set()
    action = False
    for n in record["refs"]:
        event = batch[n - 1]
        words = event["quote"]
        names = _names(words)
        if event["kind"] == source.OWNER:
            if _REPORTED.search(words) or not (_ACTION.search(words) or _INTENTION.search(words)):
                return False
            action |= bool(_ACTION.search(words))
            attested.update(names)
        if event["id"] in projects:
            project = projects[event["id"]]
            if project is None:
                return False
            # A local label never enters the prompt, returned card or cache in plaintext.
            keys = {source._digest("reviewed", project)}
        else:
            keys = {source._digest("observed", name) for name in names}
        if event["kind"] == source.OWNER:
            scopes.update(keys or {""})
        else:
            background.update(keys)
    statement = " ".join(record.get(k, "") for k in ("what", "question", "shared", "change"))
    if len(scopes) != 1 or background - scopes or _names(statement) - attested:
        return False
    record["project"] = scopes.pop()
    return action or not _PERFORMED.search(statement)


def _item(item, batch, candidates, projects):
    if not isinstance(item, dict) or not isinstance(item.get("refs"), list):
        return None
    refs = sorted({source._number(n) for n in item["refs"]})
    if not 1 <= len(refs) <= 6 or refs[0] < 1 or refs[-1] > len(batch):
        return None
    own = [batch[n - 1] for n in refs if batch[n - 1]["kind"] == source.OWNER]
    if not own:
        return None
    parent = 0 if item.get("parent") == "0" else source._number(item.get("parent"))
    if not 0 <= parent <= len(candidates):
        return None
    relation = item.get("relation")
    if relation not in RELATIONS:
        return None
    if not parent and relation in ("修正", "反证", "延续"):
        return None
    if parent and relation == "提出":
        relation = "延续"
    record = dict(parent=parent, refs=refs, relation=relation)
    for k, limit in (
        ("question", 100),
        ("what", 240),
        ("why", 200),
        ("change", 190),
        ("uncertainty", 175),
    ):
        text = item.get(k, "")
        if not isinstance(text, str) or len(text) > limit or source._SAFE.search(text):
            return None
        record[k] = text.strip()
    if not record["what"] or not record["question"]:
        return None
    if not parent:
        record["change"] = ""
    elif item.get("shared"):
        shared = item["shared"]
        if (
            isinstance(shared, str)
            and len(shared) <= 100
            and not source._SAFE.search(shared)
            and shared.strip()
        ):
            record["shared"] = shared.strip()
    # A short quote can be exact yet belong to a different conversation.
    # Only keep unrelated-looking supporting text when it is local to a
    # corroborated conversation (or when no lexical alignment is possible).
    topic = _focus_words(record["question"] + " " + record["what"])
    matched = [e for e in own if topic & _focus_words(e["quote"])]
    if matched and len(own) > 1:
        sources = {(e.get("source"), e.get("day")) for e in matched}
        record["refs"] = [
            n
            for n in refs
            if batch[n - 1]["kind"] != source.OWNER
            or (batch[n - 1].get("source"), batch[n - 1].get("day")) in sources
        ]
        own = [batch[n - 1] for n in record["refs"] if batch[n - 1]["kind"] == source.OWNER]
    if not _attribution(record, batch, projects):
        return None
    if parent and candidates[parent - 1][1].project != record["project"]:
        return None
    reason = record["why"].strip("“”「」。 ")
    if (
        reason
        and len(reason) >= 4
        and (source._PURPOSE.search(reason) or "让" in reason)
        and any(reason in e["quote"] for e in own)
    ):
        record["why"] = reason
    else:
        record["why"] = ""
    if record["question"] in ("想实现具体结果", "具体结果", "想实现什么", "具体问题"):
        record["question"] = record["what"][:80]
    return record


def _validate(items, batch, candidates, projects):
    out = []
    seen = set()
    for item in items:
        row = _item(item, batch, candidates, projects)
        if row:
            key = (
                row["parent"],
                row["relation"] if row["parent"] else row["question"],
                tuple(row["refs"]),
            )
            if key not in seen:
                seen.add(key)
                out.append(row)
    return out[:3]


def _publish(batch, candidates, rows, tracks, heads):
    # A prior question may be relevant without being true. Include every
    # consulted witness in the time boundary, never in the new evidence list.
    times = [e["at"] for e in batch]
    for k, track in candidates:
        times.extend(e["at"] for e in track.witnesses())
        times.extend((heads[k]["basisStart"], heads[k]["basisEnd"]))
    occurrences = {}
    for row in sorted(rows, key=lambda r: max(batch[i - 1]["at"] for i in r["refs"])):
        selected = [batch[i - 1] for i in row["refs"]]
        root = next(e for e in selected if e["kind"] == source.OWNER)
        if row["parent"]:
            key, track = candidates[row["parent"] - 1]
        else:
            # Anchor identity to the first statement. A new formulation of
            # the question cannot by itself create a different pursuit.
            slot = occurrences.get(root["id"], 0)
            occurrences[root["id"]] = slot + 1
            key = source._digest("pursuit", root["id"], slot)[:24]
            track = tracks.setdefault(key, _Pursuit(row["question"], root, root, row["project"]))
        previous = heads.get(key)
        if not any(_ACTION.search(e["quote"]) for e in selected if e["kind"] == source.OWNER):
            row = dict(row, uncertainty=row["uncertainty"] or "仅有本人意向，实际参与情况待核实。")
            if row["relation"] == "尝试":
                row["relation"] = "延续" if row["parent"] else "提出"
        ident = source._digest(key, row["relation"], [e["id"] for e in selected])[:24]
        card = {k: v for k, v in row.items() if k not in ("refs", "parent", "project")}
        card.update(
            id=ident,
            track=key,
            question=row.get("shared", track.question),
            title=row["question"],
            predecessor=previous["id"] if previous else "",
            events=selected,
            start=min(e["at"] for e in selected),
            end=max(e["at"] for e in selected),
            basisStart=min(times) if row["parent"] else min(e["at"] for e in batch),
            basisEnd=max(times),
        )
        track.question = card["question"]
        heads[key] = card
        track.advance(card)
        yield card


def _focus_words(value):
    return source._terms({"quote": value}) - _GENERAL


_GENERAL = set(
    "准备 打算 计划 希望 试试 决定 尝试 开始 继续 如果 通过 实现 不要 明确 优化 功能 用户 设计 使用 效果 提升 支持 做到 觉得 现在 这样 需要 方案 问题 事情 数据 系统 过程 进行 工作 体验 希望 解决 构建 直接 方式 方向 效率 目标 如何 可以 个人".split()
)


def _affinity(track, draft, batch):
    """Require an anchor in the actual passages on both sides of a proposal."""
    if track.project != draft["project"]:
        return 0
    new = [batch[n - 1] for n in draft["refs"] if batch[n - 1]["kind"] == source.OWNER]
    old_words = set().union(*(_focus_words(e["quote"]) for e in track.witnesses()))
    new_words = set().union(*(_focus_words(e["quote"]) for e in new))
    old_topic = _focus_words(track.question)
    new_topic = _focus_words(draft["question"] + " " + draft["what"])
    anchors = old_words & new_words & (old_topic | new_topic)
    score = sum(min(6, len(term)) for term in anchors)
    # A consistent goal offers additional evidence of identity. Independent
    # titles alone cannot establish a connection across unrelated material.
    if (old_topic & new_topic) and (old_words & new_words):
        score += sum(min(4, len(term)) for term in old_topic & new_topic)
    return score


def _read(model, batch, current, projects):
    # This call can be reused even when a correction changes earlier conclusions.
    fresh = {"新材料": source._lines(batch), "旧线索": []}
    output = source._ask(model, _OBSERVE, fresh, current)
    return _validate(output, batch, [], projects)


def _link(model, batch, candidates, payload, current, observations, projects):
    # One comparison at a time. The model judges a particular relation,
    # never chooses among unrelated actions by copying a passage number.
    drafts = list(observations)
    for index, draft in enumerate(observations):
        if not candidates:
            break
        score, selected = max(
            (_affinity(track, draft, batch), i) for i, (_, track) in enumerate(candidates)
        )
        if score < MIN_ANCHOR_SCORE:
            continue
        pair = {
            "新材料": [line for line in payload["新材料"] if line[0] in draft["refs"]],
            "旧线索": [dict(payload["旧线索"][selected], n=1)],
            "候选": [dict({k: v for k, v in draft.items() if k != "project"}, i=1)],
        }
        links = source._ask(model, _LINK, pair, current)
        for link in links:
            if not isinstance(link, dict):
                continue
            if any(source._number(link.get(k, 1)) != 1 for k in ("i", "parent")):
                continue
            relation = link.get("relation")
            if relation not in RELATIONS[1:]:
                continue
            revised = dict(
                draft,
                parent=selected + 1,
                relation=relation,
                change=link.get("change", ""),
                shared=link.get("shared", ""),
            )
            valid = _item(revised, batch, candidates, projects)
            if valid:
                drafts[index] = valid
                break
    return _validate(drafts, batch, candidates, projects)


def evolve(packets, model, cache, *, limit=3, current=lambda: True, projects=None):
    """Fold authorized observations into a replayable history of proposals."""
    projects = projects or {}
    cards, retained, tracks, heads = [], {}, {}, {}
    completed = 0
    blocked = False
    for batch in _windows(packets):
        if not any(e["kind"] == source.OWNER for e in batch):
            if not blocked:
                completed += 1
            continue
        decisions = {e["id"]: projects[e["id"]] for e in batch if e["id"] in projects}
        reading = "read/" + source._digest(REVISION, model.version, batch, decisions, source._lines(batch))
        drafts = cache.get(reading)
        fresh = False
        if not isinstance(drafts, list) or drafts != _validate(drafts, batch, [], projects):
            if blocked or limit <= 0:
                blocked = True
                continue
            drafts = _read(model, batch, current, projects)
            fresh = True
        retained[reading] = drafts
        if blocked:
            continue
        cited = [batch[n - 1] for row in drafts for n in row["refs"]]
        candidates = _retrieve(tracks, cited, {d["project"] for d in drafts})
        strongest = {}
        for d in drafts:
            if candidates:
                score, idx = max(
                    (_affinity(t, d, batch), i) for i, (_, t) in enumerate(candidates)
                )
                if score >= MIN_ANCHOR_SCORE:
                    strongest[idx] = max(strongest.get(idx, 0), score)
        candidates = [candidates[i] for i in sorted(strongest, key=strongest.get, reverse=True)]
        payload = _payload(batch, candidates)
        context = [
            (k, heads[k]["id"], [e["id"] for e in track.witnesses()]) for k, track in candidates
        ]
        key = "link/" + source._digest(reading, drafts, context, payload)
        record = cache.get(key)
        if not isinstance(record, list) or record != _validate(record, batch, candidates, projects):
            if limit <= 0:
                blocked = True
                continue
            record = _link(model, batch, candidates, payload, current, drafts, projects)
            fresh = True
        if fresh:
            if not current():
                raise InterruptedError("Observation generation changed")
            limit -= 1
        retained[key] = record
        cards.extend(_publish(batch, candidates, record, tracks, heads))
        completed += 1
    return cards, retained, completed
