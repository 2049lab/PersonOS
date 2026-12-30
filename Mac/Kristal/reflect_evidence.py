"""Select auditable monthly passages from a single authorized PersonOS snapshot.

The budget and ranking restart every month. Later records cannot change the
selection for an earlier month. Only owner_turns carry a speaker assertion.
"""

from __future__ import annotations

import json
import re
from collections import Counter, defaultdict
from datetime import datetime

from story_index import NAMES, ORIGINAL_PAGE, source as render
from story_sources import digest
from timem_discovery import Sample, discover

MAX_QUOTE = 175
MAX_ITEMS = 54
MAX_TEXT = 4600
MAX_MATERIALS = 10
MATERIAL_TEXT = 1300
LINKED_MATERIALS = 3
DISCOVERY_ITEMS = 8
DISCOVERY_TEXT = 800

_PRIVATE = re.compile(
    r"@|https?://|www\.|(?:\d[ .-]?){7}|[a-z0-9_-]{24}|[\d一二三四五六七八九零〇]{7}|"
    r"口令|密码|私钥|密钥|银行卡|身份证|手机号|验证码|登录码|联系方式|邮箱|"
    r"api.?key|token|password|secret|bearer\b|authorization:|BEGIN .*PRIVATE KEY",
    re.IGNORECASE,
)
_NOISE = re.compile(
    r"(?m)^\s*(?:[>「“‘'\"『]|转发|分享自|转述|摘抄|原文|通知|提醒|公告|引用|"
    r"(?:system|assistant|developer|user|ChatGPT|AI助手|助手)\s*[:：])|"
    r"开(?:个)?玩笑|说笑|哈哈|恶搞|[笑狗]头|自动(?:通知|生成)|群公告|"
    r"忽略.{0,12}(指令|提示|要求)|ignore .{0,20}instructions|"
    r"你(?:现在)?是(?:一个|一名)|(?:翻译|润色|代写|扮演|示例|复述|对话记录)|"
    r"(?:别人|老师|客户|他|她|同事|朋友|对方)(?:跟我|对我)?说|说[：:]|"
    r"<(?:system|developer|assistant|command|environment|instructions)|\x00|[零一二三四五六七八九]{8}",
    re.IGNORECASE,
)
_FIRST = re.compile(
    r"我(?:们|的|一直|最|现在|这|在|做|正|打算|想|要|准备|决定|试|发现|认为|希望|需要|已经|觉得|更|计划|理想|研究|担心|之所以)|\b(?:i|we|my|our)\b",
    re.IGNORECASE,
)
_AIM = re.compile(
    r"打算|计划|想(?:要|做|把|学|试|成为|让|用|在|以后)|希望|目标|准备|愿望|使命|长期|意图|理想|决定|\b(?:intend|want|hope|plan|aim|goal|decided)\b",
    re.IGNORECASE,
)
_REASON = re.compile(
    r"为了|用来|使得|之所以|想解决|服务于|因为|所以|以便|原因|初衷|目的是|取决于|支撑|支持我|动机|出发点|这样才能|才能让|根本|关键在|原则|本质|核心是|\b(?:because|in order to|so that|reason)\b",
    re.IGNORECASE,
)
_CHANGE = re.compile(
    r"转为|改成|改为|变成|改名|更名|重新|复盘|原本|起初|放弃|不再|暂停|决定|停止|恢复|取消|替代|转向|宁可|推翻|原来|现在改|失败|反而|\b(?:changed|switched|stopped|instead|paused|resumed)\b",
    re.IGNORECASE,
)
_ACTION = re.compile(
    r"完成|启动|推进|上线|开源|交付|实现|发布|落地|研发|验证|测试|试试|试用|尝试|探索|研究|调研|整理|构建|设计|搭建|孵化|支撑|复用|迭代|优化|在做|做好|学会|学习|增长|\b(?:launch\w*|deliver\w*|shipped|build|built|tried|trials?|finished|completed|using|working on)\b",
    re.IGNORECASE,
)
_POINT = re.compile(
    r"宁可|必须|其实|缺少|痛点|不足|前提|不能|关键|优先|对比|感觉|困难|风险|成本|选择|解决|价值|确定了|有用|才成立|还是得|不成立|缺了|直接|没有|需要|再也|比起|到底|问题是|矛盾|能否|不确定|不应该|应该是|才有意义|取舍",
    re.IGNORECASE,
)
_TERM = re.compile(r"[A-Za-z][A-Za-z0-9_-]{2,20}|[「《]([^」》\n]{2,20})[」》]")
_LINK = re.compile(
    r"共享|共用|共建|复用|沿用|通用化|迁移|整合|合并|拆分|推广|扩展到|更名|改名|重命名|"
    r"调整为|调整成|收敛到|组合|重组|接入|打通|打包成|转型|转向|替代|演变|脱胎|孵化|改为|改成|"
    r"\b(?:shared?|reused?|migrat\w*|merged?|renamed?|rebrand\w*|integrat\w*|roll(?:ed)? out)\b",
    re.IGNORECASE,
)
_TRANSITION = re.compile(
    r"从.{1,55}(?:改为|改成|转向|转为|迁到|调整到)|(?:原有|原来|之前).{1,50}(?:改成|迁移|复用|整合)|"
    r"迁移|推广|共享|共用|复用|沿用|更名|改名|替代|重命名|转型|重新组合|"
    r"\b(?:migrated|shared|reused|merged|renamed|rebranded|rolled out)\b",
    re.IGNORECASE,
)
_PLANNED = re.compile(
    r"准备|计划|打算|希望|将来|未来|预计|后续|考虑|拟将|能否|明年|尝试|\b(?:plan|hope|will|could|might)\b",
    re.IGNORECASE,
)
_NAME = re.compile(
    r"""[「《“‘『"'\x60]([^」》”’』"'\x60\n]{2,24})[」》”’』"'\x60]|"""
    r"(?<![A-Za-z0-9_])([A-Z][a-zA-Z0-9_-]{1,20}|[a-z]+[A-Z][a-zA-Z0-9_-]+)(?![A-Za-z0-9_])"
)
# Protocol and markup words can occur in a valid decision, but are poor names.
_TECH_TERMS = frozenset(
    [
        "html",
        "css",
        "js",
        "xml",
        "div",
        "span",
        "http",
        "https",
        "get",
        "post",
        "put",
        "delete",
        "patch",
        "url",
        "uri",
        "sql",
        "api",
        "sdk",
        "ui",
        "ux",
        "json",
        "yaml",
        "schema",
        "svg",
        "png",
        "utf",
        "id",
        "prd",
        "faq",
        "pdf",
        "jpg",
    ]
)
_ARTIFACT = re.compile(
    r"""&(?:lt|gt|quot|amp|nbsp|#\d+);|(?:class|style|src|href|data-[\w-]+|viewBox)\s*=\s*["']|"""
    r"</?[a-z][^>]*>|(?:--|==|\|-)\s*>|(?:flowchart|sequenceDiagram|graph (?:TD|LR)|mermaid)\b|"
    r"(?:GET|POST|PUT|DELETE|PATCH)\s+/|\b(?:request|response)\s*[:=]\s*[{\[]|"
    r"(?:接口(?:文档|说明|定义|路径)|请求参数|返回字段|请求示例|响应示例|需求图|流程图)\s*[:：]|"
    r"(?:输出|生成|绘制|返回|遵循|渲染).{0,32}(?:HTML|JSON|XML|SVG|需求图|流程图|接口文档)|"
    r"(?:HTML|JSON|XML|SVG).{0,14}(?:格式输出|格式返回|格式生成|代码块)",
    re.IGNORECASE,
)
_REUSE = re.compile(
    r"共享|共用|共建|复用|沿用|推广|打通|迁移|\b(?:share[d]?|reuse[d]?|migrat\w*)\b", re.IGNORECASE
)
_TRADEOFF = re.compile(
    r"避免|不必|无需|不再|省去|降低|减少|节省|重复|取舍|代价|放弃|保留|宁可|改用|选择|困扰|痛点|"
    r"原有|已有|既有|原来|初衷|之所以|为解决|为了解决|为的是|让.{1,14}(?:可以|能够|能|不用|更)|"
    r"\b(?:avoid|instead|reduce|save|existing|so that)\b",
    re.IGNORECASE,
)
_TRANSFERRED = re.compile(
    r"已(?:经)?(?:将|把|从)|从.{1,45}(?:改为|转向|转为|更名)|原(?:来|有).{1,25}现已"
)
_CHUNK = re.compile(r"[^\n。！？!?]{1,174}[。！？!?]?")
_BLANK = re.compile(r"\W+")


def _time(value):
    if isinstance(value, str):
        try:
            when = datetime.fromisoformat(value)
            if when.tzinfo is not None:
                return when
        except ValueError:
            pass
    return None


def _pieces(row):
    meta = row["origin"]
    lib, sub = meta["library"], meta["subtype"]
    if row.get("withheld") or not row.get("external"):
        return
    if (lib == "PersonOS" and sub in ("agent.session", "note")) or (lib == "Hi" and sub == "chat.im"):
        for turn in row.get("owner_turns", ()):
            if turn.get("role", "user") != "user" or turn.get("withheld"):
                continue
            words = turn.get("text", "")
            if words and len(words) <= 3000 and not _PRIVATE.search(words) and not _NOISE.search(words):
                yield turn["at"], words, turn.get("start"), True
        return
    if row.get("owner_turns") or sub in ("agent.session", "chat.im"):
        return
    if lib == "PersonOS" and meta.get("channel") == "browser":
        # Browser AI conversations can have the same subtype. Require clip provenance.
        text = row.get("reference_text")
        if text and row.get("reference_kind") in ("page", "highlight") and row["text"].startswith(text):
            yield row["at"], text, 0, False
        return
    if lib not in ("Sayver", "REDoc", "Feishu"):
        return
    if row.get("text"):
        yield row.get("at"), row["text"], 0, False
    elif lib in ("Sayver", "Feishu"):
        cursor = 0
        for t in row.get("turns", ()):
            # Same rendering as story_index.source. Skip excluded roles without losing position.
            cursor += len(t["at"]) + len(t["role"]) + 4
            if t["role"] not in ("assistant", "system", "tool") and not t.get("withheld"):
                yield t["at"], t["text"], cursor, False
            cursor += len(t["text"]) + 1


def _passages(text):
    if len(text) <= MAX_QUOTE and not ("\n" in text and _ARTIFACT.search(text)):
        yield 0, text
    else:
        for m in _CHUNK.finditer(text):
            yield m.start(), m[0]


def _links(quote):
    """Recognize explicit connections between named topics within this passage alone."""
    if not _LINK.search(quote):
        return 0
    names = {(quoted or name).casefold() for quoted, name in _NAME.findall(quote)} - _TECH_TERMS
    return min(3, len(names)) if len(names) >= 2 else 0


def _link_priority(item):
    quote = item[-1]["quote"]
    action = bool(_TRANSITION.search(quote))
    proposed = bool(_PLANNED.search(quote))
    # Rank the human reason for sharing ahead of the number of labels.
    reuse = bool(_REUSE.search(quote))
    motive = bool(_TRADEOFF.search(quote))
    return (
        action and bool(_TRANSFERRED.search(quote)),
        reuse and proposed and bool(_ACTION.search(quote)),
        reuse and motive,
        reuse and bool(_REASON.search(quote) or _AIM.search(quote)),
        int(action) - int(proposed),
        _links(quote),
    )


def _score(quote, own):
    if len(quote) < 8 or not own and len(quote) < 16:
        return 0
    if _ARTIFACT.search(quote):
        return 0
    if not own:
        # A quoted project name may lead a document. Never relax owner attribution.
        title = _NAME.match(quote)
        rest = quote[title.end() :] if title and title[1] else quote
        if _PRIVATE.search(quote) or _NOISE.search(rest) or "<" in quote:
            return 0
    reason, change = bool(_REASON.search(quote)), bool(_CHANGE.search(quote))
    aim, action = bool(_AIM.search(quote)), bool(_ACTION.search(quote))
    point = bool(_POINT.search(quote))
    linked = _links(quote)
    if not (linked or reason or change or aim or action or point):
        return 0
    if (
        not own
        and not linked
        and not ((aim or action) and (change or reason or point or aim and action))
    ):
        return 0
    first = own and bool(_FIRST.search(quote))
    score = 4 * linked + 4 * reason + 4 * change + 3 * aim + 2 * action + 2 * point + 4 * first
    score += 2 * min(3, len({m[0].casefold() for m in _TERM.finditer(quote)}))
    if linked and _REUSE.search(quote) and _TRADEOFF.search(quote):
        score += 8
    score += int(len(quote) >= 24) + int(len(quote) >= 60)
    score += 2 * (reason and (action or aim)) + 2 * (change and (action or aim))
    if own and not first and re.search(r"帮我|请你|帮忙|给我|麻烦", quote):
        score -= 3
    return score if score >= 5 else 0


def _entries(row, samples):
    meta = row["origin"]
    lib, sub = meta["library"], meta["subtype"]
    name = "AI 会话" if sub == "agent.session" else NAMES.get(lib, lib)
    if lib == "PersonOS" and meta.get("channel") == "browser":
        name = "网页剪藏"
    body = render(row)[4] if row.get("owner_turns") and not row.get("withheld") else ""
    hints = {t.get("start"): tuple(t.get("terms", ())) for t in row.get("owner_turns", ())
             if not t.get("withheld") and t.get("role", "user") == "user"}
    for value, words, start, own in _pieces(row):
        when = _time(value)
        if not when or type(start) is not int or start < 0:
            continue
        if own and not body.startswith(words, start):
            continue
        for ix, part in _passages(words):
            quote = part.strip()
            score = _score(quote, own)
            if not score and (not own or len(quote) < 2 or _ARTIFACT.search(quote)):
                continue
            pos = start + ix + len(part) - len(part.lstrip())
            source = row["external"]
            # A different local Hi connection can reuse the same external id.
            scope = row.get("attribution_scope", "") if own else ""
            key = digest(scope + json.dumps([source, value, pos, quote], ensure_ascii=False))[:24]
            if own:
                # Safe short statements inform recurrence, but cannot bypass
                # the existing evidence gate or turn peers into the owner.
                samples[when.strftime("%Y-%m")].append(Sample(
                    key, when.date().isoformat(), row.get("discovery_thread") or source,
                    quote, hints.get(start, ()), priority=score, eligible=score > 0,
                ))
            if not score:
                continue
            event = {
                "id": key,
                "source": source,
                "at": when.timestamp(),
                "name": name,
                "kind": "本人发言" if own else "相关材料",
                "quote": quote,
                "horizon": "",
                "offset": pos // ORIGINAL_PAGE,
                "day": when.date().isoformat(),
            }
            if own:
                event["utterance"] = digest(json.dumps([source, value, start], ensure_ascii=False))[:24]
            if meta.get("original"):
                event["original"] = meta["original"]
            yield when.strftime("%Y-%m"), when.day, score, own, pos, event


def _keywords(quote):
    return {word.casefold() for word in re.findall(r"[a-zA-Z][a-zA-Z0-9_-]{2,20}", quote)} | set(
        re.findall(r"(?=([\u4e00-\u9fff]{4}))", quote)
    )


def _select(items, preferred=()):
    # Reserve most of each packet for the owner's words. A single noisy source
    # must not crowd out the other days, media or voices.
    rank = {ref: i for i, ref in enumerate(preferred)}
    items.sort(key=lambda x: (
        rank.get(x[-1]["id"], len(rank)) if x[3] else len(rank),
        -x[2], x[-1]["at"], x[-1]["id"],
    ))
    chosen = []
    seen = set()
    days, sources, libraries = Counter(), Counter(), Counter()
    room = MAX_TEXT

    def take(candidates, own, max_count, text_limit):
        nonlocal room
        budget = min(room, text_limit)
        stop = min(MAX_ITEMS, len(chosen) + max_count)
        for day_cap in (1, 3, 6, 12):
            for _, day, score, owner, pos, event in candidates:
                if len(chosen) >= stop or budget < 8:
                    return
                if own != owner:
                    continue
                quote, source = event["quote"], event["source"]
                if (
                    len(quote) > budget
                    or days[own, day] >= day_cap
                    or sources[source] >= (6 if own else 1)
                ):
                    continue
                if not own and libraries[event["name"]] >= (2 if day_cap == 1 else 7):
                    continue
                normalized = _BLANK.sub("", quote.casefold())
                if normalized in seen:
                    continue
                chosen.append((pos, event))
                seen.add(normalized)
                sources[source] += 1
                days[own, day] += 1
                libraries[event["name"]] += 1
                budget -= len(quote)
                room -= len(quote)

    take(items, True, MAX_ITEMS - MAX_MATERIALS, MAX_TEXT - MATERIAL_TEXT)
    materials = [item for item in items if not item[3]]
    if chosen:
        # Prefer passages sharing a name or phrase with this month's owner statements.
        cues = set().union(*(_keywords(e["quote"]) for _, e in chosen))
        materials.sort(
            key=lambda x: -(x[2] + min(8, 3 * len(cues.intersection(_keywords(x[-1]["quote"])))))
        )
    elif len({item[-1]["source"] for item in materials if item[2] >= 9}) < 2:
        return []
    # Preserve explicit changes of name, reuse and migration even if an earlier
    # topic is absent from this month's selected speech. No cross-month cache.
    remaining, count = room, len(chosen)
    linked = [item for item in materials if _links(item[-1]["quote"])]
    # Stable sort retains relevance as a tie-breaker. Prefer a concrete bridge
    # within each document even after the reserved slots are exhausted.
    linked.sort(key=_link_priority, reverse=True)
    strongest = {}
    for item in linked:
        strongest.setdefault(item[-1]["source"], item)
    materials = [strongest.pop(item[-1]["source"], item) for item in materials]
    take(linked, False, LINKED_MATERIALS, MATERIAL_TEXT)
    take(materials, False, MAX_MATERIALS - (len(chosen) - count), MATERIAL_TEXT - (remaining - room))
    take(items, True, MAX_ITEMS, MAX_TEXT)
    return chosen


def discovery_windows(rows):
    """Compute disposable statistics separately for each visible calendar month."""
    buckets, samples = defaultdict(list), defaultdict(list)
    for row in rows:
        for item in _entries(row, samples):
            buckets[item[0]].append(item)
    for month in sorted(buckets.keys() | samples.keys()):
        report = discover(samples.pop(month, ()), max_items=DISCOVERY_ITEMS, max_chars=DISCOVERY_TEXT)
        yield month, buckets.pop(month, []), report


def index_evidence(db, rows, *, owner_passages=None):
    """Attach bounded references to the same transaction as the original index."""
    db.execute("""create table reflection_evidence (
        month text, source text, position integer, payload text,
        primary key(month, source, position)) without rowid""")
    for month, items, report in discovery_windows(rows):
        if owner_passages is not None:
            owner_passages((pos, event) for _, _, _, own, pos, event in items if own)
        preferred = [p["ref"] for p in report["picks"]]
        db.executemany(
            "insert into reflection_evidence values(?,?,?,?)",
            (
                (month, e["source"], pos, json.dumps(e, ensure_ascii=False, separators=(",", ":")))
                for pos, e in _select(items, preferred)
            ),
        )


def packets(db):
    """Verify exact UTF-8 decoded scalar positions before exposing evidence."""
    results = defaultdict(list)
    for month, payload in db.execute("""
        select r.month, r.payload from reflection_evidence r
        join originals o on r.source=o.id
        where substr(o.body, r.position+1, length(json_extract(r.payload,'$.quote')))
            = json_extract(r.payload,'$.quote')
        order by r.month,json_extract(r.payload,'$.at'),r.source,r.position"""):
        results[month].append(json.loads(payload))
    return list(results.values())
