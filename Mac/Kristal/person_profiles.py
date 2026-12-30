"""Local, evidence-bound observations and reversible cross-channel proposals."""
from __future__ import annotations

import re
import unicodedata
from collections import Counter, defaultdict
from itertools import combinations

from person_sources import HISTORY

# These classify what was said in a particular conversation. Do not infer a
# person's disposition, job, relationships or a platform's role from its name.
OBSERVATIONS = {
    "decide": r"我来?拍板|我决定|就这么定|按这个方案执行|我来?定方案|必须(?:在|交付|完成|发布)|I(?:'ll| will) decide",
    "deliver": r"验收|交付|上线|发布版本|排期|里程碑|评审|发版|提测|部署|ship(?:ping)?|release plan",
    "care": r"记得(?:吃|喝|休息|带伞|加衣)|别太累|早点休息|到家报个平安|身体怎么样|注意保暖|好好休息|take care|get some rest",
    "help": r"我(?:可以|来|会)?帮你|我替你|我给你(?:带|留|送|准备)|我去接你|我来接你|let me help|pick you up",
    "invite": r"一起(?:去|吃|喝|玩|跑|看|散步)|约个时间|周末见|要不要来|join us|meet for",
    "consult": r"你觉得|你怎么看|有何建议|听听你的意见|大家怎么看|what do you think",
}
PATTERNS = {k: re.compile(v, re.I) for k, v in OBSERVATIONS.items()}
SCENES = {
    "work": re.compile(r"版本|里程碑|排期|交付|上线|部署|提测|验收|需求|项目|会议|评审|工作|方案|release|deadline|client", re.I),
    "daily": re.compile(r"早饭|晚饭|吃饭|休息|午餐|喝水|带伞|加衣|到家|保暖|周末|接你|散步|dinner|weekend|rest", re.I),
}
UNRELIABLE = re.compile(r"^\s*(?:转发|摘录|引用|>|\[|据说|听说|他说|她说|对方说| forwarded)|"
                        r"不要说|不是我|我没有|我没说|并非|我不是|验证码|密码|口令|https?://|@|\d{7,}", re.I)
NAMED = re.compile(r"[「《【“]([^」》】”\n]{3,18})[」》】”]|(?<!\w)#([\w-]{3,18})|"
                   r"(?<![A-Za-z])([A-Z][A-Za-z0-9_-]{4,18})(?![A-Za-z])")
INTRO = re.compile(r"我(?:就是|是|在)\s*(微信|WeChat|Hi|飞书|Feishu)\s*(?:上|里)?(?:的|叫|昵称是|名字是)\s*"
                   r"[「“]?([\w·-]{2,24})", re.I)
GENERIC = re.compile(r"你好|谢谢|收到|辛苦|早上好|晚安|周末愉快|没问题|麻烦|好的|记得吃饭|早点休息|"
                     r"大家|今天|明天|昨天|请确认|安排一下|见面|有时间|准备好了|到时候|我来拍板|必须交付|"
                     r"更新一下|进度如何|可以吗|有空吗|给你发|工作群|项目进度|工作计划|谢谢大家|会议纪要|"
                     r"hello|thanks|wechat|feishu|please|meeting|project|review|personos|today", re.I)


def norm(text):
    return re.sub(r"\s+", "", unicodedata.normalize("NFKC", text)).casefold()


def platform(name):
    return {"WeChatImport": "WeChat", "微信": "WeChat", "飞书": "Feishu",
            "FeishuImport": "Feishu", "wechat": "WeChat", "feishu": "Feishu", "hi": "Hi"}.get(name, name)


def pair(a, b):
    return "".join(sorted((a, b)))


def _topics(text):
    for match in NAMED.finditer(text):
        topic = next(t for t in match.groups() if t)
        if not GENERIC.search(topic):
            yield topic


def _profile(name, events):
    events = sorted(events, key=lambda e: -e["at"])[:HISTORY]
    facts, topics, scenes = defaultdict(list), Counter(), defaultdict(dict)
    for event in events:
        quote = event["quote"]
        if UNRELIABLE.search(quote):
            continue
        topics.update(sorted(set(_topics(quote))))
        # A channel is not a scene. A single account can show both patterns.
        matched = [scene for scene, pattern in SCENES.items() if pattern.search(quote)]
        for key, pattern in PATTERNS.items():
            if pattern.search(quote):
                facts[key].append(event)
                if len(matched) == 1:
                    scenes[matched[0]].setdefault(key, event)
    return dict(name=name, count=len(events), start=events[-1]["at"], end=events[0]["at"],
                topics=[k for k, _ in topics.most_common(6)],
                facets=[dict(kind=k, count=len(examples), evidence=examples[:2]) for k, examples in facts.items()],
                scenes=scenes, recent=events[:2])


def _combined(profiles):
    # Recompute from currently visible source observations only. An imported
    # history and the live copy of the same service are not independent votes.
    kinds, topics = defaultdict(list), defaultdict(set)
    scenes = defaultdict(dict)
    for profile in profiles:
        name = profile["name"]
        for scene, facts in profile.pop("scenes").items():
            for kind, evidence in facts.items():
                if kind not in scenes[scene] or evidence["at"] > scenes[scene][kind]["at"]:
                    scenes[scene][kind] = evidence
        for t in profile["topics"]:
            topics[t].add(platform(name))
        for facet in profile["facets"]:
            if name not in kinds[facet["kind"]]:
                kinds[facet["kind"]].append(name)
    return dict(common=sorted(t for t, services in topics.items() if len(services) >= 2),
                scenes=[dict(id=name, observations=[dict(kind=k, evidence=e) for k, e in scenes[name].items()])
                        for name in SCENES if name in scenes],
                contexts=[dict(kind=k, sources=sorted(v), shared=len(set(map(platform, v))) > 1)
                          for k, v in kinds.items()])


def _anchors(events):
    # Compare named topics and uncommon pieces of longer phrases separately.
    # Overlapping fragments count once, never as independent corroboration.
    entries = {}
    fragments = 0
    for e in events[:HISTORY]:
        text = e["quote"]
        if UNRELIABLE.search(text):
            continue
        for topic in _topics(text):
            entries.setdefault(("topic", norm(topic)), (topic, e))
        for run in re.findall(r"[\u3400-\u9fff]{6,}", NAMED.sub(" ", text)):
            for i in range(min(len(run) - 5, 32)):
                fragment = run[i:i + 6]
                if fragments >= 256:
                    break
                if ("phrase", fragment) not in entries and not GENERIC.search(fragment):
                    entries["phrase", fragment] = (fragment, e)
                    fragments += 1
    return entries


def _signals(a, b, common, entries, names, accounts):
    same = bool(names[a] & names[b])
    intros = {}
    for left, right in ((a, b), (b, a)):
        for e in accounts[left][:HISTORY]:
            if UNRELIABLE.search(e["quote"]):
                continue
            for channel, alias in INTRO.findall(e["quote"]):
                if (platform(channel.casefold()) == platform(accounts[right][0]["name"])
                        and norm(alias) in names[right]):
                    intros.setdefault(left, e)
                    break
    accepted, proof, phrases = [], {}, set()
    for key in sorted(common, key=lambda k: (k[0] != "topic", k[1])):
        topic, ea = entries[a][key]
        _, eb = entries[b][key]
        if (norm(ea["quote"]) == norm(eb["quote"]) or norm(topic) in names[a] | names[b]
                or any(norm(topic) in norm(t) or norm(t) in norm(topic) for t in accepted)):
            continue
        if key[0] == "phrase":
            ids = {ea["id"], eb["id"]}
            if phrases & ids:
                continue
            phrases.update(ids)
            # Show the complete common phrase, not a truncated indexing token.
            left, right = ea["quote"], eb["quote"]
            i, j = left.find(topic), right.find(topic)
            while i > 0 and j > 0 and left[i-1] == right[j-1] and left[i-1].isalnum() and len(topic) < 24:
                i, j = i - 1, j - 1
                topic = left[i] + topic
            while (i + len(topic) < len(left) and j + len(topic) < len(right) and len(topic) < 24
                   and left[i + len(topic)] == right[j + len(topic)] and left[i + len(topic)].isalnum()):
                topic += left[i + len(topic)]
        accepted.append(topic)
        proof[ea["id"]] = ea
        proof[eb["id"]] = eb
        if len(accepted) == 3:
            break
    if not accepted and len(intros) == 2:
        accepted = [accounts[a][0]["alias"], accounts[b][0]["alias"]]
    if not accepted or (not same and not intros and len(accepted) < 2):
        return None
    for e in intros.values():
        proof[e["id"]] = e
    return dict(shared=accepted, evidence=list(proof.values()),
                reason="intro" if intros else ("alias" if same else "context"))


def _suggest(people, accounts, blocked):
    roots = {p["id"]: p["parent"] for p in people}
    names, postings, entries = {}, defaultdict(list), {}
    for key in roots:
        entries[key] = _anchors(accounts[key])
        names[key] = {norm(alias) for e in accounts[key] for alias in (e["alias"], e.get("previousAlias")) if alias}
        for anchor in entries[key]:
            postings[anchor].append(key)
    candidates = defaultdict(list)
    # Reciprocal, explicit introductions can support a proposal even when the
    # conversations have no topic in common. A single matching name cannot.
    by_name = defaultdict(set)
    for key, aliases in names.items():
        for alias in aliases:
            by_name[platform(accounts[key][0]["name"]), alias].add(key)
    referred = set()
    for key in roots:
        for event in accounts[key][:HISTORY]:
            if UNRELIABLE.search(event["quote"]):
                continue
            for channel, alias in INTRO.findall(event["quote"]):
                options = by_name[platform(channel.casefold()), norm(alias)]
                if len(options) > 6:
                    continue
                for other in options:
                    if (roots[key] == roots[other] or
                            platform(accounts[key][0]["name"]) == platform(accounts[other][0]["name"])):
                        continue
                    if (other, key) in referred:
                        candidates[key, other] = []
                    referred.add((key, other))
    for anchor, keys in postings.items():
        if not 2 <= len(keys) <= 6:
            continue
        for a, b in combinations(keys, 2):
            if roots[a] != roots[b] and accounts[a][0]["name"] != accounts[b][0]["name"]:
                candidates[a, b].append(anchor)
    excluded = {pair(roots[k[:64]], roots[k[64:]]) for k in blocked if k[:64] in roots and k[64:] in roots}
    matches, conflicts = {}, defaultdict(set)
    for (a, b), common in candidates.items():
        k = pair(roots[a], roots[b])
        if k in excluded:
            continue
        signals = _signals(a, b, common, entries, names, accounts)
        if signals is None:
            continue
        for left, right in ((a, b), (b, a)):
            conflicts[roots[left], platform(accounts[right][0]["name"])].add(roots[right])
        if k not in matches or len(signals["shared"]) > len(matches[k]["shared"]):
            matches[k] = dict(id=k, left=roots[a], right=roots[b], **signals)
    for row in matches.values():
        left, right = row["left"], row["right"]
        row["ambiguous"] = any(len(conflicts[root, platform(event["name"])]) > 1
                               for root in (left, right) for event in row["evidence"])
    return sorted(matches.values(), key=lambda p: (p["ambiguous"], p["reason"] != "intro", p["id"]))


def describe(people, accounts, own, blocked):
    groups = defaultdict(list)
    self_events = defaultdict(list)
    for p in people:
        key = p["id"]
        for e in own.get(key, []):
            self_events[e["name"]].append(e)
        p["aliases"] = sorted({alias for e in accounts[key]
                               for alias in (e["alias"], e.get("previousAlias")) if alias})
        observations = defaultdict(list)
        for event in accounts[key]:
            observations[event["name"]].append(event)
        p["profiles"] = [_profile(k, v) for k, v in observations.items()]
        groups[p["parent"]].extend(p["profiles"])
    for p in people:
        if p["parent"] == p["id"]:
            p["combined"] = _combined(groups[p["id"]])
    profiles = [_profile(k, v) for k, v in sorted(self_events.items())]
    return dict(people=people, suggestions=_suggest(people, accounts, set(blocked)),
                ownerProfiles=profiles, ownerCombined=_combined(profiles))
