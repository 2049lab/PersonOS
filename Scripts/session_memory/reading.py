"""One TiMem session input. No storage, model discovery or retrieval from the source."""

from __future__ import annotations

import json
import re
from collections import Counter, defaultdict
from datetime import datetime
from hashlib import sha256
from pathlib import Path
from zoneinfo import ZoneInfo

import local_inputs
import story_sources

ZONE = ZoneInfo("Asia/Shanghai")
BUDGET = 20500
LIMIT = 260
SENSITIVE = re.compile(
    r"(?:https?|file|ssh|s3|codex)://|(?:/Users/|/home/|/private/|/var/)|[\w.+-]{1,100}@\S+|(?:\d[ .-]?){8}|[a-z0-9_/+=-]{28}|"
    r"(?:sk-|gh[pousr]_|xox[baprs]-|maas-|AKIA)[a-z0-9_-]{6,}|<\||[\x00-\x08\x0b-\x1f\x7f]|"
    r"密码|私钥|密钥|手机号|身份证|验证码|账号|银行卡|登录码|令牌|口令|邮箱|key\s*[:=]|"
    r"api.?key|password|passwd|secret|sessionid|token|bearer|authorization|cookie|private key|"
    r"@|(?:\d{1,3}\.){3}\d{1,3}|<[/]?(?:environment_context|system|developer|hook|tool_call|subagent|permissions)|"
    r"^[ \t]*(?:# AGENTS\.md|You are (?:an?|Codex) |import |from [a-z_.]+ import |def |function )",
    re.IGNORECASE,
)
QUESTION = re.compile(
    r"[?？]$|^(?:为什么|怎么|如何|能不能|是否|what |how |why )", re.IGNORECASE
)
STATEMENT = re.compile(
    r"^(?:我(?:决定|已经|打算|计划|选择|希望|想要|更喜欢|不想|准备|喜欢)|I (?:decided|plan|prefer|want)\b)",
    re.IGNORECASE,
)
PROMPT = (
    Path(__file__).with_name("l2.md").read_text()
    + """
本次阅读 AI 会话。另附一个简短具体的 title。固定输出
{"id":"S","title":"标题","summary":"摘要","summary_refs":["U1","A2"],"claims":[],"signals":[]}。
U 是用户侧位置，A 是助手发言。引用数组只用输入中的 U、A 编号。助手报告成果须标明来源并引用 A。未见回答的提问不能当作已解答的回看线索。不得输出任何凭据、联系方式、路径、网址和长编号。
关于本人时 claims 的 about 固定为“本人”，另附 basis，限“自述”“行为观察”“助手解读”“他人评价”。自述只引 U，行为观察至少引两条 U，助手解读必须引 A，写明是助手看法。对象陈述写出具体对象。无从确认的个人归属不输出。摘要和各条目最多引六处。
"""
)


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def digest(value):
    return sha256(encode(value).encode()).hexdigest()


def visible(item):
    if (
        item.get("visibility") not in ("app", "domain")
        or item.get("withheld")
        or item.get("kind") != "conversation"
        or item.get("subtype") != "agent.session"
        or (item.get("metadata") or {}).get("channel") != "agents"
    ):
        return False
    return bool(item["metadata"].get("id") and item.get("payload"))


def messages(item):
    """Conflicting native IDs cannot prove which text to quote."""
    found = {}
    for row in item["payload"].get("messages", []):
        key = row.get("id")
        if not key:
            continue
        if found.setdefault(key, row) != row:
            found[key] = None
    result = []
    for key, row in found.items():
        if (
            not row
            or row.get("withheld")
            or row.get("role") not in ("user", "assistant")
        ):
            continue
        blocks = row.get("content") or []
        if any(b.get("withheld") for b in blocks):
            continue
        text = story_sources.plain(blocks)
        if not text.strip() or story_sources._AGENT_WRAPPER.match(text):
            continue
        clock = datetime.fromisoformat(row["at"])
        if clock.tzinfo is None:
            raise ValueError("Unknown time zone")
        result.append((clock.timestamp(), key, row, text, clock.astimezone(ZONE)))
    return sorted(result, key=lambda r: r[:2])


def passages(text):
    """Keep scalar offsets into the original. Never join across an omitted line."""
    fenced = False
    start = None
    end = 0
    for line in text.splitlines(keepends=True):
        pos, end = end, end + len(line)
        fence = line.lstrip().startswith(("```", "~~~"))
        if fence or fenced or SENSITIVE.search(line.rstrip()):
            if start is not None:
                yield start, text[start:pos]
                start = None
            if fence:
                fenced = not fenced
        elif start is None:
            start = pos
    if start is not None:
        yield start, text[start:]


def prepare(item):
    """L1 buckets and L2 inputs share identity and event time but use different filters."""
    days = defaultdict(Counter)
    texts = []
    last = 0
    for at, key, row, text, local in messages(item):
        last = max(last, at)
        bucket = days[local.date().isoformat()]
        if row["role"] == "user":
            bucket["users"] += 1
            words = story_sources._owner_message(row, None, True)
            cleaned = local_inputs._clean(words, agent=True) if words else ""
            if cleaned:
                bucket["eligible"] += 1
                bucket["chars"] += len(cleaned)
                bucket["hour_%02d" % local.hour] += 1
                bucket["questions"] += int(bool(QUESTION.search(cleaned)))
        else:
            bucket["replies"] += 1
        for start, part in passages(text):
            for offset in range(0, len(part), 4000):
                raw = part[offset : offset + 4000]
                value = raw.strip()
                if re.search(r"[\w\u3400-\u9fff]", value):
                    texts.append(
                        dict(
                            id=key,
                            role=row["role"],
                            at=row["at"],
                            text=value,
                            offset=start + offset + len(raw) - len(raw.lstrip()),
                        )
                    )
    return days, texts, last


def split(texts):
    group = []
    size = 0
    for t in texts:
        cost = len(encode(t["text"])) + 30
        if group and (len(group) == LIMIT or size + cost > BUDGET):
            yield group
            group, size = [], 0
        group.append(t)
        size += cost
    if group:
        yield group


def cite(t, limit=140):
    return {**t, "text": t["text"][:limit]}


def extract(texts):
    """Produce a labelled, quote-only first pass even when MLX is absent."""
    users = [t for t in texts if t["role"] == "user"]
    replies = [t for t in texts if t["role"] == "assistant"]
    selected = []
    for t in users[:1] + users[-1:] + replies[-1:]:
        if t not in selected:
            selected.append(t)
    refs = [
        cite(t)
        for t in sorted(
            selected,
            key=lambda t: (datetime.fromisoformat(t["at"]), t["id"], t["offset"]),
        )
    ]
    claims, signals = [], []
    for t in users:
        value = t["text"]
        if len(value) > 160 or t["offset"] or "\n" in value:
            continue
        if QUESTION.search(value):
            signals.append(
                dict(
                    question=value,
                    why="用户侧提问，是否解决需看后续",
                    refs=[cite(t, 160)],
                )
            )
        elif STATEMENT.match(value) and not re.search(
            r"[?？]|转发|引述|比如|假设|示例", value
        ):
            claims.append(
                dict(text=value, basis="用户侧原话，未核验归属", refs=[cite(t, 160)])
            )
    return dict(
        title=(users or replies or [{"text": ""}])[0]["text"][:56],
        summary="\n".join(
            ("用户" if t["role"] == "user" else "助手") + "「" + t["text"] + "」"
            for t in refs
        ),
        summary_refs=refs,
        claims=claims[-5:],
        signals=signals[-3:],
    )


def packet(group):
    if "summary_refs" not in group[0]:
        sources, body = {}, []
        for n, t in enumerate(group, 1):
            ref = ("U" if t["role"] == "user" else "A") + str(n)
            sources[ref] = (
                dict(
                    id=t["id"],
                    at=t["at"],
                    role=t["role"],
                    offset=t["offset"],
                    length=min(len(t["text"]), 420),
                ),
                t["text"][:420],
            )
            body.append([ref, t["text"]])
        return dict(id="S", messages=body), sources

    # Only evidence from the same ordered set of validated parts can support a merge.
    sources, parts = {}, []
    for part in group:
        names = {}
        for k, locator in part["citations"].items():
            ref = k[0] + str(len(sources) + 1)
            sources[ref] = (locator, part["evidence"][k])
            names[k] = ref
        compact = dict(
            summary=part["summary"],
            summary_refs=[names[k] for k in part["summary_refs"]],
        )
        for field in ("claims", "signals"):
            compact[field] = [
                dict(entry, refs=[names[k] for k in entry["refs"]])
                for entry in part[field]
            ]
        parts.append(compact)
    body = dict(
        id="S",
        task="按顺序合并同一会话各段，保留最终状态和重要修正。引用已给编号。",
        readings=parts,
    )
    for length in (140, 70, 24, 0):
        body["evidence"] = {k: v[1][:length] for k, v in sources.items()}
        if len(encode(body)) <= BUDGET:
            break
    return body, sources


def analyze(model, group):
    body, sources = packet(group)
    prompt = PROMPT + encode(body)
    if len(prompt) > 24000:
        raise ValueError("Oversized packet")
    result = json.loads(model(prompt))
    if not isinstance(result, dict) or result.get("id") != "S":
        raise ValueError("Mismatched reading")
    used = {}

    def refs(row, name="refs"):
        values = row.get(name)
        if (
            not isinstance(values, list)
            or not 1 <= len(values) <= 12
            or any(not isinstance(v, str) or v not in sources for v in values)
        ):
            raise ValueError("Citation outside input")
        used.update(dict.fromkeys(values))
        return list(dict.fromkeys(values))

    def text(row, name, limit):
        value = row.get(name)
        if (
            not isinstance(value, str)
            or not 1 <= len(value.strip()) <= limit
            or SENSITIVE.search(value)
        ):
            raise ValueError("Unsafe or missing field")
        return " ".join(value.split())

    summary_refs = refs(result, "summary_refs")
    for field in ("signals", "claims"):
        if not isinstance(result.get(field), list) or len(result[field]) > 3:
            raise ValueError("Invalid items")
    claims, signals = [], []
    for c in result["claims"]:
        if not isinstance(c, dict):
            raise ValueError("Invalid claim")
        claim = dict(
            about=text(c, "about", 80), text=text(c, "text", 350), refs=refs(c)
        )
        if claim["about"] in ("我", "用户", "用户本人", "本人"):
            basis = c.get("basis")
            owners = sum(ref.startswith("U") for ref in claim["refs"])
            if basis not in ("自述", "行为观察", "助手解读", "他人评价") or (
                (basis == "自述" and owners != len(claim["refs"]))
                or (basis == "行为观察" and owners < 2)
                or (basis == "助手解读" and owners == len(claim["refs"]))
            ):
                raise ValueError("Unsupported personal attribution")
            claim.update(about="本人", basis=basis)
        claims.append(claim)
    for c in result["signals"]:
        if not isinstance(c, dict):
            raise ValueError("Invalid signal")
        tags = c.get("domains", [])
        if (
            not isinstance(tags, list)
            or len(tags) > 2
            or any(
                not isinstance(t, str) or not re.fullmatch(r"D(0[1-9]|1[0-6])", t)
                for t in tags
            )
        ):
            raise ValueError("Unrecognized reading domain")
        signal = dict(
            question=text(c, "question", 160),
            why=text(c, "why", 240),
            refs=refs(c),
            domains=tags,
        )
        if (
            len(signal["refs"]) == 1
            and sources[signal["refs"][0]][1].strip() == signal["question"]
        ):
            continue
        signals.append(signal)
    return dict(
        title=text(result, "title", 90),
        summary=text(result, "summary", 350),
        summary_refs=summary_refs,
        claims=claims,
        signals=signals,
        citations={k: sources[k][0] for k in used},
        evidence={k: sources[k][1] for k in used},
    )
