"""Offline, extractive replay of attributed statements. See docs/directions.md.

A direction is a candidate for review. A shared mention supports a connection,
never completion, causation, authorship, or ownership of a project.
"""

from __future__ import annotations

import hashlib
import re
from collections import Counter, defaultdict
from datetime import date, datetime, timedelta
from typing import Iterable

_DAY = 86400
_MAX_GAP = 21 * _DAY
_STAGE_SPAN = 42 * _DAY
_PRIVATE = re.compile(
    r"@|https?://|[/\\]|[\w.+-]+@[a-z]|(?:\d[ -]?){7}|[a-z\d_-]{24}|"
    r"账号|联系方式|电话|登录码|账号|账户名|邮箱|[\d一二三四五六七八九零〇]{7}|(?:\d[ .-]?){7}|密码|密钥|手机号|银行卡|身份证|口令|验证码|私钥|api.?key|token|secret|password|bearer\b",
    re.I,
)
_FORWARD = re.compile(
    r"^(?:转发|转述|摘录|引用|原文|分享自|代发|[「“>‘\"『]|(?:system|assistant|user|developer)\s*[:：])"
    r"|(?:他|她|朋友|对方|同事|别人|老师|客户)(?:跟我|对我)?说|[:：]\s*[「“‘\"『]|"
    r"(?:润色|翻译|代写|改写|转述|摘抄|续写|写一段|对话记录|示例|复述|请总结|台词|[\w ]{1,14}说[:：])|"
    r"(?:^|\n)\s*[\w .-]{1,14}\s*[:：]\s*(?:我|I )|[“「「『‘\"](?:我|I )|"
    r"你(?:现在)?是(?:一个|一名)|(?:模拟|扮演|假设你|帮我写一|请写出|代我写)",
    re.I,
)
_SPECULATION = re.compile(
    r"如果|假如|假设|要不要|是不是|也许|要是|比如|万一|要不|能不能|会不会|也可能|\b(?:if|could|might)\b",
    re.I,
)
_REQUEST = re.compile(
    r"帮我|你帮|希望你|你对我|给我研究|我想(?:问|知道|看看|聊|跟你|了解一下)|要求你|我需要你|我希望看到|你能|能否|请你|麻烦你|给我(?:列|说|找|写)|\b(?:can you|please|i wonder)\b",
    re.I,
)
_HORIZON = re.compile(
    r"这辈子|一辈子|终身|一生|未来[一二三五十\d]+年|今年|明年|本年度|年底|本季度|下季度|本月|这个月|下个月|这周|本周|下周|今天|明天|今日|明日|\b(?:this (?:year|month|week)|today|tomorrow|lifetime)\b",
    re.I,
)
_INTENT = re.compile(
    r"(?<![让要给替帮叫劝问])我(?:(?:这辈子|一辈子|今年|本周|今天)?的(?:长远|人生|年度|短期)?目标是|(?:一直|最|现在|还|也|更|今年|本周|这周|本月|今天|明年|明天)?"
    r"(?:打算|想要|想(?!了|想|起|到|问|的|一想|过|着)|计划|希望|准备|要(?!是|不)|决定|理想是))"
    r"|\bi (?:want to|plan to|intend to|hope to|aim to|will)\b|\bmy goal is\b",
    re.I,
)
_REASON = re.compile(
    r"(?:我的(?:出发点|初衷|动机|目的|理由)是|我之所以.{1,36}?是因为|(?:就是|主要是|是)?为了(?!什么|啥)|(?<!不)是因为|服务于|(?<!不)是希望|目的(?:就)?是|以便|我希望借此|\b(?:so that|in order to|my reason is)\s+)([^，。！？；\n,!?.;]{3,72})",
    re.I,
)
_PROGRESS = re.compile(
    r"(?<![给让要等])我(?:今天|昨天|刚刚?|已经|目前|最近|现在|还|这周|又|也|先|正在|在|这边){0,3}(?:做了|试了|尝试|用过|做|试|实测|验证|研究|研究了|测试|跑了|跑通|对齐|写了|整理|调研|搭了|实现|接了)|\bi (?:built|tried|tested|made|started|am working)\b",
    re.I,
)
_JUDGMENT = re.compile(
    r"我们(?:准备|会|做的是|要|做了)|我觉得|我认为|我发现|我担心|我的理解|我更倾向|我们(?:决定|确定|打算|希望|准备|要做)|核心是|关键在|本质上|目标是|导致|这样才能|问题是|主要原因|因为|所以|否则|最大的(?:问题|价值)|\bi (?:think|believe)\b",
    re.I,
)
_CHANGES = (
    ("重启", r"重新(?:开始|启动|做|推进)|恢复(?:做|推进)|重启|\b(?:resumed|restarted)\b"),
    (
        "暂停",
        r"不再做|先不做|不做了|叫停|暂停|停止|放弃|搁置|取消|\b(?:stopped|paused|dropped)\b",
    ),
    ("调整", r"改为|改做|转而|换成|转向|改变主意|\b(?:switched|changed)\b"),
    ("进展", r"完成了?|做完了?|上线了?|交付了?|发布了?|\b(?:finished|completed|shipped)\b"),
)
_TRANSITIONS = tuple(
    (
        label,
        re.compile(
            r"(?:我(?:决定|已经|今天|刚刚|刚|最终|还是|先|又|现在|确认|把){0,3}|"
            r"\bi (?:have |decided to )?)(?:[a-zA-Z][a-zA-Z0-9-]{1,20} )?(?:" + expr + ")",
            re.I,
        ),
    )
    for label, expr in _CHANGES
)
_STATE = {
    "意向": "表达意向",
    "用意": "提到用意",
    "重启": "提到重启",
    "暂停": "提到暂停",
    "调整": "提到调整",
    "取舍": "表达取舍",
    "计划": "提到计划",
    "尝试": "提到尝试",
    "进展": "提到进展",
}
_SKIP = set(
    """the for and this that with from you are would could not what how have can your will want plan goal today tomorrow when why just was which need about into our also more make using one don't some use like time get for has then there please think now should only work any out where way working had done test new because
自己 不是 一个 这个 那个 什么 时候 用户 现在 之前 之后 今天 明天 大家 一下 感觉 一点 个人 东西 这样 怎么 可能 问题 需求 方式 事情 逻辑 方案 效果 时间 方面 阶段 场景 样子 朋友 原因 想法 角度 情况 目标 其实 人员 技术 方向 项目 价值 内容 任务 经验 计划 工作 产品 能力 设计 过程 视角 概念 开发 功能 业务 同学 同事 公司 团队 老师 结果 目的 例子 版本 人家 客户 模式 层面 形式 结构 情绪 区别 意义 代码 信息 世界 机会 机制 思路 基础 成本 问题 大概 好像 位置 重点 标准 关系 内部 部分 变化 大佬 整体 对象 示例 操作 其它 其他 策略 可能性 数量 需求 资料 工具 方法 具体 一种 反馈 资源 体验 能力 大哥 模型 研究 目前 这里 后面 前面 一些 建议 细节 进度 相关 用途""".casefold().split()
)
_NAMES = re.compile(
    r"[a-zA-Z][a-zA-Z0-9-]{2,22}|[A-Z]{2}(?![a-zA-Z])|[「《]([^」》\n]{2,20})[」》]"
)
_FILLER = re.compile(
    r"^(?:做|用|有|想|把|实现|需要|不是|看|搞|就是|希望|没有|觉得|可以|还有|知道|发现|这个|我|你|希望|感觉|建议|比如|好像|直接|什么|那么|一个|已经|目标|计划|能够|怎么|认为|进行|一些|应该|正常|还是|其他|对齐|比较|支持|开始|成为|完成|上线|最后|一定|试试|继续|打算|决定|准备|学习|没有|等|需要|提供)|(?:东西|问题|方案|可能|一下|同学|时候|感觉|这个|什么|的话|出来|需要|实现|觉得|怎么样|可以|朋友|同事|老师|哥|总)$"
)
_SENTENCE = re.compile(r"[^。！？\n!?]+[。！？!?]*")


def _key(*parts: str) -> str:
    return hashlib.sha256("\0".join(parts).encode()).hexdigest()[:24]


def _read(quote: str) -> tuple[str, str, str]:
    """Only attribute changes with a local first-person predicate."""
    intent = _INTENT.search(quote)
    request = _REQUEST.search(quote)
    uncertain = _SPECULATION.search(quote) or quote.endswith(("?", "？", "吗", "呢"))
    negative = re.search(
        r"没说|没决定|没想|无意|不曾|不是为了|并非|不打算|不是我|我不是|没打算|并未|\b(?:not|never|didn.t)\b|还没|不想|不打算|并不|并没|没有|未完成|没(?:有)?做|不希望|不能|从未|不准备",
        quote,
    )
    if (
        request
        and (not intent or request.start() <= intent.end() + 1)
        and not (
            intent
            and intent.start() < request.start()
            and re.search(r"[，,]", quote[intent.end() : request.start()])
        )
    ):
        return "提问", "", ""
    if re.search(
        r"我们确定了|我们原本|原则应该|宁可.+也要|缺了.{2,40}就|需要.{2,12}就用|最重要的|取决于|才有意义|才成立|最关键|不成立|优先考虑|必须得",
        quote,
    ):
        return "取舍", "", ""
    means = re.search(
        r"(?:能够|可以|用来|用以|来)(?:支持|帮助|支撑)我(?:去|进行|实现)?([^，。！？,;； ]{3,32})",
        quote,
    )
    if means and not negative and not _SPECULATION.search(quote[: means.end()]):
        return "用意", "", means[1]
    if uncertain and not (
        intent
        and not _SPECULATION.search(quote[: intent.end() + 4])
        and re.match(
            r"[^，。；,?!！？]{3,}(?:[，,；]|  *(?:但是|然后|所以|因为))", quote[intent.end() :]
        )
    ):
        return "提问", "", ""
    if negative and not (
        intent
        and len(quote[intent.end() :]) > 4
        and negative.start() > intent.end()
        and re.search(r"[,，。； ]", quote[intent.end() + 2 : negative.start()])
    ):
        return "判断", "", ""
    reason = _REASON.search(quote)
    purpose = reason[1].strip() if reason and not negative else ""
    if re.search(
        r"(?:老板|他|她|同事|对方|客户|助手|朋友|别人|经理|组长|他们)(?:是|也|现在)?为了", quote
    ):
        return "提及", "", ""
    if not negative and not uncertain:
        for label, pattern in _TRANSITIONS:
            if pattern.search(quote) and not (
                label == "进展" and re.search(r"我决定|\bi decided to", quote, re.I)
            ):
                return label, "", purpose
    if intent and len(quote[intent.end() :].strip()) >= 3:
        # Prefer the intended window over the reporting date.
        clause = re.split(r"[,，;；]", quote[intent.start() :], maxsplit=1)[0]
        horizon = _HORIZON.search(clause) or _HORIZON.search(
            quote[max(0, intent.start() - 6) : intent.start()]
        )
        return "意向", horizon[0] if horizon else "", purpose
    if purpose and re.search(
        r"我|我们|规划|计划|设计|初衷|目的|决定|准备|目标|\b(?:i|my|we)\b", quote, re.I
    ):
        return "用意", "", purpose
    if re.search(
        r"同步下规划|我们(?:计划|会开源|做的是|确定了|打算|决定|的目标是)|准备直接|计划做",
        quote,
    ):
        return "计划", "", ""
    if _PROGRESS.search(quote) and not negative:
        return "尝试", "", ""
    if _JUDGMENT.search(quote) or negative:
        return "判断", "", ""
    return "提及", "", ""


def _terms(quote: str, hints: Iterable[str]) -> list[str]:
    raw = [m[1] or m[0] for m in _NAMES.finditer(quote)]
    raw.extend(re.findall(r"[\u4e00-\u9fff]{2}\s+[A-Za-z][\w-]{2,14}(?!\w)", quote, re.ASCII))
    raw.extend(t for t in hints if 2 <= len(t) <= 16 and t in quote and t.isalpha())
    words = {}
    for term in raw:
        key = term.casefold()
        if key not in _SKIP and not _FILLER.search(key) and len(set(key)) > 1:
            words.setdefault(key, term)
    return list(words.values())[:24]


def _aim(quote: str, kind: str) -> str:
    """Preserve the result the speaker named. Do not invent a normalized objective."""
    if kind != "意向":
        return ""
    match = _INTENT.search(quote)
    if not match:
        return ""
    clause = re.split(r"[,，；。！!?？]", quote[match.end() :], maxsplit=1)[0].strip()
    clause = re.split(r"\s+(?:然后|但是|因为|所以|其实|假如)", clause)[0].strip()
    # Keep the speaker's complete predicate when the first clause defers the object.
    if len(clause) < 3:
        clause = quote[match.end() :].strip(" 。")
    if re.search(
        r"为什么|为啥|怎么|怎[么样]|说的|是不是|哪里|多少|能否|你|帮忙|这东西|这些|还是|聊聊|[\w-]+ 下$",
        clause,
    ):
        return ""
    if re.search(
        r"^(?:申请|理解成|能够理解|买|跟|就是|这样|更加|这个|那个|试试$|知道|先看|说|听|让|叫|临时)|报销|明文|登录|申请|什么时候|试一试$|提交一下|改个|换个|重命名|教程|[a-z]+ 下|能是一个|只是|一下$|上班|下班|看一下|出去看看|再看看",
        clause,
    ):
        return ""
    if re.match(
        r"^(?:被|因此|感到|变得|把它|用它|找人|当时|临时|去哪里|弄一下|这样|做这个|要不要)",
        clause,
    ):
        return ""
    if re.search(r"^(?:[A-Za-z0-9_-]+)?(?:切换|更新|修改|安装|打开|搜索|删除|关闭)", clause):
        return ""
    if clause.isascii() and len(clause.split()) < 2:
        return ""
    return clause if 3 <= len(clause) <= 100 else ""


def _period(day: date, horizon: str) -> list[int]:
    """Local calendar interval in the speaker's clock. Relative labels recur."""
    h = horizon.casefold()
    if h in ("这辈子", "一辈子", "终身", "一生", "lifetime"):
        return [0, date.max.toordinal() + 1]
    if h in ("今年", "明年", "本年度", "年底", "this year"):
        y = day.year + int(h == "明年")
        return [date(y, 1, 1).toordinal(), date(y + 1, 1, 1).toordinal()]
    if h in ("本月", "这个月", "下个月", "this month", "本季度", "下季度"):
        span = 3 if h.endswith("季度") else 1
        month = day.year * 12 + (day.month - 1) // span * span + span * int(h.startswith("下"))
        return [date(i // 12, i % 12 + 1, 1).toordinal() for i in (month, month + span)]
    if h in ("这周", "本周", "下周", "this week"):
        monday = day - timedelta(days=day.weekday()) + timedelta(weeks=int(h == "下周"))
        return [monday.toordinal(), monday.toordinal() + 7]
    if h in ("今天", "明天", "今日", "明日", "today", "tomorrow"):
        start = day.toordinal() + int(h in ("明天", "明日", "tomorrow"))
        return [start, start + 1]
    return []


def observe(source: str, name: str, turn: dict) -> list[dict]:
    """Take a trusted owner's turn, never an unlabelled chat export or summary."""
    text = turn["text"]
    if turn.get("withheld") or turn.get("role", "user") != "user":
        return []
    if not 4 <= len(text) <= 1600 or _FORWARD.search(text.strip()) or _PRIVATE.search(text):
        return []
    when = datetime.fromisoformat(turn["at"].replace("Z", "+00:00"))
    if when.tzinfo is None:
        return []
    result = []
    for match in _SENTENCE.finditer(text):
        quote = match[0].strip()
        if not 5 <= len(quote) <= 320 or _FORWARD.search(quote):
            continue
        kind, horizon, purpose = _read(quote)
        evidence = quote
        if kind in _TURNING:
            # A decision's object is local to the clause containing its verb.
            pattern = dict(_TRANSITIONS)[kind]
            evidence = next((s for s in re.split(r"[,，；;]", quote) if pattern.search(s)), "")
        terms = _terms(evidence, turn.get("terms", ()))
        if kind == "意向" and not _aim(quote, kind):
            kind, horizon, purpose = "提及", "", ""
        if not terms and (kind in _TURNING or kind == "意向"):
            # Without a language-specific tokenizer, use only a short stated object.
            noun = re.search(
                r"(?:建好|打理|做好|研究|学习|暂停|重启|放弃|完成|推进|恢复|开发|制作|记录|练习|拍摄|出版|维护)(?:了|一份|一本|一个)?([\u4e00-\u9fff]{2,8})(?=[，。！!.,]|$)",
                evidence,
            )
            if noun:
                terms = [noun[1]]
        if not terms and kind not in _STATE:
            continue
        result.append(
            dict(
                id=_key(source, turn["id"], str(match.start()), quote),
                source=source,
                name=name,
                at=when.timestamp(),
                kind=kind,
                quote=quote,
                horizon=horizon,
                period=_period(when.date(), horizon),
                purpose=purpose,
                terms=terms,
                position=match.start(),
                turn=_key(source, turn["id"]),
                aim=_aim(quote, kind),
            )
        )
    return result


def _weight(event: dict) -> int:
    return {
        "调整": 10,
        "暂停": 10,
        "重启": 10,
        "意向": 8,
        "进展": 7,
        "用意": 6,
        "尝试": 5,
        "计划": 5,
        "取舍": 6,
        "较长周期": 6,
        "较短周期": 6,
        "判断": 3,
        "提问": 1,
        "提及": 0,
    }[event["kind"]] + 3 * bool(event["purpose"])


def _split(trail: list[dict]) -> Iterable[list[dict]]:
    active = []
    for item in trail:
        if active and (
            item["at"] - active[-1]["at"] > _MAX_GAP
            or item["at"] - active[0]["at"] >= _STAGE_SPAN
            or item["kind"] in ("调整", "暂停", "重启")
        ):
            yield active
            active = []
        active.append(item)
    if active:
        yield active


def _stage(topic: str, entries: list[dict], query: str) -> dict:
    # Select examples from different expressions, on different days when possible.
    def rank(e):
        return (
            bool(query and query in e["quote"].casefold()),
            _weight(e),
            12 <= len(e["quote"]) <= 130,
            e["at"],
            e["id"],
        )

    ranked = sorted(entries, key=rank, reverse=True)
    selected = {}
    for e in ranked:
        selected.setdefault(e["kind"], e)
        if len(selected) == 4:
            break
    examples = list(selected.values())
    intent = next((e for e in ranked if e["kind"] == "意向"), None)
    if intent and intent not in examples:
        examples.append(intent)
    # Keep explicit differences visible even if multiple quotes share a role.
    for e in ranked:
        if e["kind"] in ("意向", "取舍") and e not in examples and len(examples) < 6:
            examples.append(e)
    if len(examples) < 3:
        for e in (entries[0], entries[-1]):
            if e not in examples and len(examples) < 3:
                examples.append(e)
    purpose = next((e["purpose"] for e in examples if e["purpose"]), "")
    focus = ranked[0]
    label = focus["kind"]
    related = Counter(
        t
        for e in entries
        for t in e["terms"]
        if topic.casefold() not in t.casefold() and t.casefold() not in topic.casefold()
    )
    repeated = [term for term, n in related.most_common(2) if n >= 2]
    title = focus["aim"] or (
        " · ".join(repeated) if len(repeated) == 2 else focus["quote"].strip("。！")
    )
    fields = ("id", "at", "source", "name", "kind", "quote", "horizon")
    return dict(
        id=_key(topic.casefold(), entries[0]["id"]),
        start=entries[0]["at"],
        end=entries[-1]["at"],
        title=label + " · " + title[:38] + ("…" if len(title) > 38 else ""),
        purpose="原话里的用意 · " + purpose if purpose else "",
        events=[{k: e[k] for k in fields} for e in sorted(examples, key=_order)],
    )


def _order(event: dict) -> tuple:
    return event["at"], event["source"], event["position"], event["id"]


_WEAK = set(
    """ok md hi hh gg cc aa ai show name run clean push read user data docs idea ui qa id to we it is of no so do me go in on off pro new you app case demo todo yes
事情 个人 方式 账号 风格 质量 框架 基建 场景 用户 核心 同时 思考 大概 真的 时间 逻辑 结论 名字 记录 数据 目的 本质 玩意 水平 地方 市场 环境 意思 大家 这种 观点 感觉 大家 方面 知识 文章 细节 习惯 视角 领域 含义 方向 模型 业务 角色 价值 意义 产品 我们 训练 内容 能力 名称""".split()
)
_TURNING = {"暂停", "调整", "重启", "进展"}
_ACTION = {"意向", "尝试", "计划", "用意", "取舍"} | _TURNING


def _valid(term: str) -> bool:
    return (
        term not in _WEAK
        and (len(term) > 2 or not term.isascii())
        and not re.search(
            r"^(?:作为|对于|然后|基本|试试|我要|一个|这个|我在|的是|这个|这种|关于|就是|类似|比如)|(?:个人|用户|标准|一个|什么|方面|感觉|可能|玩意|还是|没有|能够|自我|应当|要做|的是|首先)$",
            term,
        )
    )


def _specific(term: str) -> bool:
    return term.isascii() and len(term) >= 4 or len(term) >= 3 and not term.isascii()


def _seeds(items: list[dict], postings: dict, intentions_only: bool):
    """An intent or an observed initiative starts a path. Noise cannot start one."""
    for e in items:
        if e["kind"] not in _ACTION or (intentions_only and e["kind"] != "意向"):
            continue
        aim = e["aim"]
        if e["kind"] == "意向" and not aim:
            continue
        terms = [t for t in e["terms"] if _valid(t.casefold())]
        targets = [t for t in terms if t in aim] if aim else terms
        if not targets:
            continue
        if (
            aim
            and len(aim) < 5
            and not e["horizon"]
            and not any(t.isascii() and t in aim for t in terms)
        ):
            continue
        if e["kind"] == "取舍" and (
            len(e["quote"]) < 15
            or not any(
                _specific(t.casefold()) and len(postings[t.casefold()]) >= 2 for t in targets
            )
        ):
            continue
        if e["purpose"]:
            action = e["quote"].split(e["purpose"])[0]
            targets = [t for t in targets if t in action] or targets
        contained = {
            a
            for a in targets
            if any(
                " " in b and a != b and b.endswith(" " + a) and len(postings[b.casefold()]) >= 2
                for b in targets
            )
        }
        targets = [t for t in targets if t not in contained]

        def strength(t: str, e=e):
            key = t.casefold()
            freq = len(postings[key])
            # Prefer specific recurring terms near the stated object.
            return (
                3 * _specific(key)
                + 2 * (freq >= 2)
                + 2 * (freq >= 4)
                + 2 * (t.isascii() and len(t) >= 5)
                + 6 * (" " in t and freq >= 2)
                + 4 * (e["aim"].casefold().endswith(key) and len(key) > 2 and " " not in key)
                + 7 * ("「" + t + "」" in e["quote"])
                + 4 * (len(t) >= 4 and not t.isascii() and len(postings[key]) > 1)
                + 4 * (t.isascii() and len(t) >= 6 and not t.islower())
                - 5 * (" " in t and freq == 1)
                + int(t[:1].isupper())
                + 2 * (not t.isascii() and len(t) >= 4)
                - 2 * (freq > 60),
                -e["quote"].find(t),
                len(t),
            )

        target = max(targets, key=strength)
        key = target.casefold()
        if (
            e["kind"] == "尝试"
            and len(e["quote"]) < 12
            and not any(i["aim"] for i in postings[key])
        ):
            continue
        if not _specific(key) and len(postings[key]) < 2:
            continue
        if aim and not (
            e["horizon"]
            or "目标" in e["quote"]
            or re.search(
                r"想(?:要)?(?:做|学|把|完成|成为|试|以后)|打算|计划|希望|决定|准备|理想是|想用|想开发|想实践|想写|想考|想在|\bi (?:want to|plan to|intend to|aim to|hope to|will)\b",
                e["quote"],
                re.I,
            )
            or len(postings[key]) >= 2
            and len(aim) >= 6
        ):
            continue
        if len(postings[key]) == 1 and not (aim or e["kind"] in _TURNING or e["purpose"]):
            continue
        yield target, e


def _related(seed: dict, target: str, postings: dict, *, expanded: bool) -> list[dict]:
    """Direct evidence and corroborated joins only. Never follow a chain of guesses."""
    key = target.casefold()
    secondary = {
        t.casefold()
        for t in seed["terms"]
        if _valid(t.casefold()) and t.casefold() not in key and key not in t.casefold()
    }
    matches = {seed["id"]: seed}
    # On a strong anchor the first seed already included the whole posting
    # list. Additional seeds can still contribute distinct secondary evidence.
    complete = len(key) >= 5 or len(postings[key]) <= 12
    primary = () if expanded and complete else postings[key]
    for e in primary:
        other = {t.casefold() for t in e["terms"]} & secondary
        if (
            (
                _specific(key)
                and (
                    len(key) >= 5
                    or e["kind"] not in ("提及", "提问")
                    or len(postings[key]) <= 16
                )
            )
            or other
            or e["source"] == seed["source"]
            or len(postings[key]) <= 12
            or e["kind"] in _TURNING
        ):
            matches[e["id"]] = e
    # A noun and its own expansion are one cue. Background nouns after the
    # stated outcome do not turn an unrelated conversation into goal evidence.
    secondary = {t for t in secondary if not any(t != u and t in u for u in secondary)}
    if seed["aim"]:
        secondary = {t for t in secondary if t in seed["aim"].casefold()}
    if key.endswith("者") and len(key) >= 4:
        for e in postings[key[:-1]]:
            if e["source"] == seed["source"] and abs(e["at"] - seed["at"]) < _DAY:
                matches[e["id"]] = e
    for word in sorted(secondary):
        if not _specific(word) or len(postings[word]) > 60:
            continue
        for e in postings[word]:
            common = secondary.intersection(t.casefold() for t in e["terms"])
            if len(common) >= 2 or (
                word in seed["aim"].casefold() and len(word) >= 4 and len(postings[word]) <= 20
            ):
                matches[e["id"]] = e
    return sorted(matches.values(), key=_order)


def _parallel(seed: dict, other: dict, anchor: str) -> dict | None:
    """A shared object plus contained scopes suggests association, not a parent fact."""
    a, b = seed["period"], other["period"]
    if not a or not b or a == b or not _specific(anchor) or not other["aim"]:
        return None
    if not all(anchor in e["aim"].casefold() for e in (seed, other)):
        return None
    if a[0] <= b[0] and b[1] <= a[1]:
        return dict(other, kind="较短周期", purpose="")
    if b[0] <= a[0] and a[1] <= b[1]:
        return dict(other, kind="较长周期", purpose="")
    return None


def _status(marks: list[dict]) -> str:
    """A later wish is not evidence of a restart, nor does it erase prior work."""
    latest = marks[-1]["kind"]
    if latest == "意向":
        for earlier in reversed(marks[:-1]):
            role = earlier["kind"]
            if role == "暂停":
                return "暂停后再提意向"
            if role in ("尝试", "进展", "重启"):
                return "先有尝试，后述意向"
    return _STATE[latest]


def directions(
    events: Iterable[dict], query: str = "", *, intentions_only: bool = False
) -> list[dict]:
    """Fold the authorized time slice before search, so matching cannot alter history."""
    query = query.strip().casefold()
    items = {}
    postings = defaultdict(list)
    for e in sorted(events, key=_order):
        identity = (e["source"], e["at"], e["quote"])
        if identity in items:
            continue
        items[identity] = e
        for term in e["terms"]:
            postings[term.casefold()].append(e)

    paths = {}
    for title, seed in _seeds(list(items.values()), postings, intentions_only):
        # The goal view keeps distinct outcomes and horizons even on the same project.
        key = (
            title.casefold(),
            seed["aim"].casefold() if intentions_only else "",
            (str(seed["period"]) if seed["period"] else seed["horizon"])
            if intentions_only
            else "",
        )
        if key not in paths:
            paths[key] = (title, seed, {})
        path = paths[key][2]
        for e in _related(seed, title, postings, expanded=bool(path)):
            if intentions_only and e["kind"] == "意向":
                scope = str(e["period"]) if e["period"] else e["horizon"]
                if (e["aim"].casefold(), scope) != key[1:]:
                    e = _parallel(seed, e, key[0])
                    if e is None:
                        continue
            path[e["id"]] = e

    result = []
    for key, (title, seed, path) in paths.items():
        trail = sorted(path.values(), key=_order)
        if query and not any(query in e["quote"].casefold() for e in trail):
            continue
        marks = [e for e in trail if e["kind"] in _ACTION and key[0] in e["quote"].casefold()]
        # A lone comparison or an administrative exchange is not a direction.
        if all(m["kind"] in ("取舍", "计划", "尝试") for m in marks) and len(marks) < 2:
            continue
        days = len({int(e["at"] // _DAY) for e in trail})
        if (
            not any(m["kind"] in _TURNING or m["aim"] or m["purpose"] for m in marks)
            and days < 2
        ):
            continue
        state = _status(marks)
        if intentions_only:
            title = seed["aim"]
        score = (
            min(8, len(marks)) * 2
            + min(8, days)
            + 5 * any(m["aim"] for m in marks)
            + 8 * any(m["purpose"] for m in marks)
            + 6 * any(m["kind"] == "取舍" for m in marks)
            + 4 * any(m["kind"] == "计划" for m in marks)
            + 4 * any(m["kind"] in _TURNING for m in marks)
            + 2 * _specific(key[0])
            + 6 * any(m["horizon"] for m in marks)
            + 5 * bool(" " in key[0] and len(marks) > 1)
            + 6 * (len({e["name"] for e in trail}) > 1)
            + 5 * (len(seed["aim"]) >= 10)
            + 2 * min(3, len({m["kind"] for m in marks}))
        )
        result.append(
            (
                score,
                dict(
                    id=_key("direction", *key),
                    title=title,
                    state=state,
                    start=trail[0]["at"],
                    end=trail[-1]["at"],
                    count=len(trail),
                    stages=[_stage(title, chunk, query) for chunk in _split(trail)],
                ),
            )
        )
    result.sort(key=lambda g: (-g[0], -g[1]["end"], g[1]["id"]))
    return [g for _, g in result]
