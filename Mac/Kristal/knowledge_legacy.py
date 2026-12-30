"""Read historical card files without exposing course-specific fields on memories."""
from __future__ import annotations

from typing import Annotated, Any, Literal
from urllib.parse import quote

from pydantic import BaseModel, ConfigDict, Field, StringConstraints, model_validator

Text = Annotated[str, StringConstraints(strict=True, pattern=r"\S")]
Row = dict[str, Any]


class Source(BaseModel):
    model_config = ConfigDict(extra="allow", strict=True)
    title: Text | None = None
    label: Text | None = None
    file: Text | None = None
    url: Text | None = None

    @model_validator(mode="after")
    def check_reference(self) -> Source:
        if not (self.title or self.label or self.file or self.url):
            raise ValueError("Missing reference")
        return self


class Implementation(BaseModel):
    model_config = ConfigDict(extra="allow", strict=True)
    name: Text
    method: Text
    sources: list[Source] = Field(default_factory=list)


class Explanation(BaseModel):
    """Keep editorial extensions without prescribing one lesson layout."""

    model_config = ConfigDict(extra="allow", strict=True, allow_inf_nan=False)
    title: Text
    method: str = ""
    application: str = ""
    math: list[tuple[str, Text]] | None = None
    notation: Text | None = None
    reading: Text | None = None

    @model_validator(mode="after")
    def check_formula(self) -> Explanation:
        if "math" in self.model_fields_set and not (self.math and self.notation and self.reading):
            raise ValueError("Formula rows require notation and reading")
        return self


class LegacyCard(Explanation):
    schemaVersion: Literal[2]
    id: Annotated[str, Field(pattern=r"^[A-Za-z0-9_-]{1,96}$")]
    definition: Text
    takeaway: Text
    principle: Text
    example: Text
    limitations: Text
    sources: Annotated[list[Source], Field(min_length=1)]
    aliases: list[str] = Field(default_factory=list)
    variants: list[Explanation] = Field(default_factory=list)
    implementations: list[Implementation] = Field(default_factory=list)
    chartLessons: list[Row] = Field(default_factory=list)
    lookupNote: str = ""


def source_text(card: Row) -> str:
    """Reproduce the old plain-text Item block so existing source exports remain identical."""
    parts = [card.get(k) for k in ("title", "definition", "takeaway", "principle")]
    if card.get("math"):
        parts.append(card["notation"])
        parts.extend(f"{label} " + "$$" + tex + "$$" for label, tex in card["math"])
        parts.append(card["reading"])
    parts.extend(card.get(k) for k in ("method", "example", "application", "limitations"))
    return "\n\n".join(p for p in parts if isinstance(p, str) and p.strip())


def reference(source: Row, *, archived: bool = False) -> str:
    file = source.get("file")
    host = "qpp" if archived else "local"
    url = f"personos-source://{host}/" + quote(file) if file else source.get("url")
    name = (source.get("title") or source.get("label") or source.get("description") or file or url or "")
    if file and (not source.get("title") or name == file):
        name = file.split("/")[-1]
    if source.get("ref"):
        name = f"{source['ref']}　{name}"
    if url:
        safe = name.replace("[", r"\[").replace("]", r"\]")
        name = f"[{safe}](<{url}>)"
    if source.get("locator") and source["locator"] != name:
        name += " · " + source["locator"]
    if source.get("sha256"):
        name += "  " + chr(96) + source["sha256"][:9] + chr(96)
    return name


def calculation(row: Row) -> list[str]:
    if not row.get("math"):
        return [row.get("method", "")]
    lines = [row["notation"]]
    for label, tex in row["math"]:
        lines.append("$$\n" + tex + "\n$$")
    lines.extend([row["reading"], row.get("process", "")])
    if row.get("method"):
        lines.extend(["#### 计算细节", row["method"]])
    return lines


def example(title: str, *texts: str) -> str:
    paragraphs = ["### " + title, *(s for s in texts if s)]
    return "\n".join("> " + line for line in "\n\n".join(paragraphs).splitlines())


def chapter(lesson: Row) -> list[str]:
    parts = ["### " + lesson["title"], lesson["body"]]
    if lesson.get("eq"):
        parts.append("$$\n" + lesson["eq"] + "\n$$")
    return [*parts, reference({"title": lesson["name"] + " ↗", "url": lesson["url"]})]


def supplements(c: Row, *, archived: bool) -> list[str]:
    def cite(source: Row) -> str:
        return reference(source, archived=archived)

    blocks = []
    insight = c.get("insight")
    if insight:
        blocks += ["## " + insight["insight"], insight.get("method"), example("对照", insight["example"]),
                   insight.get("reason"), insight.get("limit")]
        for pair in insight.get("comparisons", []):
            blocks += ["### " + " · ".join(pair["names"]), pair["reason"]]
    if c.get("variants"):
        blocks.append("## 相关变体")
    for v in c.get("variants", []):
        blocks += ["### " + v["title"], v.get("definition"), v.get("principle"),
                   *calculation(v), example("算例", v["example"]) if v.get("example") else "",
                   v.get("application"), v.get("limitations")]
    if c.get("implementations") or c.get("implementation") or c.get("guide"):
        blocks += ["## 本地实现", c.get("implementation"), c.get("guide")]
    for f in c.get("implementations", []):
        blocks += ["### " + f["name"], f["method"]]
        if f.get("example"):
            blocks.append(example("规则算例" if f.get("warning") else ("合成行情" if archived else "示例"), f["example"]))
        blocks += [f.get("limitations"), f.get("warning")]
        blocks.extend(cite(s) for s in f.get("sources", []))
        if f.get("revision"):
            blocks.append(("QPP · " if archived else "版本 · ") + f["revision"])
    if c.get("versions"):
        blocks += ["## 配置版本", *(cite(s) for s in c["versions"])]
    blocks += ["## 参考资料", *(cite(s) for s in c["sources"])]
    if c.get("chapters"):
        blocks += ["### 原章节", *(cite(s) for s in c["chapters"])]
    return blocks


def markdown(c: Row, *, archived: bool = False) -> str:
    """Use archived formatting only to verify an older edition against its unchanged original."""
    out = [c["definition"], "**" + c["takeaway"] + "**"]
    for key in ("chart", "grid"):
        if c.get(key):
            fig = c[key]
            title = fig["title"].replace("[", r"\[").replace("]", r"\]")
            out += [f"![{title}](attachment:{key})", fig.get("caption")]
    for i, (_, label, text) in enumerate(c.get("signposts", [])):
        out += [f"### {chr(65+i)}　{label}", text]
    extra = []
    for lesson in c.get("chartLessons", []):
        if not c.get("fresh") and lesson["type"] == "主讲" and not (archived and c["id"] in ("macd", "q-149")):
            out += chapter(lesson)
        else:
            extra.extend(chapter(lesson))
    if c.get("heading"):
        out.append("## " + c["heading"])
    out.append(c["principle"])
    for p in c.get("parts", []):
        out += ["### " + p["name"], p["role"]]
    for p in c.get("positions", []):
        out += [f"### {p['label']} · {p['name']}", p["description"]]
    if c.get("positions"):
        out.append("## 到期损益")
    if c.get("category") == "strategy":
        out.append("## " + ("研究步骤" if c.get("kind") == "官方框架" else "配置规则"))
    if not c.get("configSummary"):
        out += calculation(c)
    contrast = c.get("contrast", {})
    out.append(example(c.get("exampleTitle") or ("持仓示例" if c.get("category") == "strategy" else "算例"),
                       c["example"], *(contrast.get(k, "") for k in ("change", "result", "why"))))
    if c.get("premium"):
        out += ["## 内在价值和时间价值", c["premium"]]
    if c.get("greeks"):
        out.append("## 到期前的五项敏感度")
        for name, text in c["greeks"]:
            out += ["### " + name, text]
    if c.get("sensitivity"):
        out.append(example("股价上涨时的盈亏", c["sensitivity"]))
    if c.get("extension"):
        out += ["## " + c["extension"]["title"], c["extension"]["body"]]
    if c.get("execution"):
        out += ["## " + (c.get("executionTitle") or "执行与成本"), c["execution"]]
    if c.get("configSummary"):
        out += ["### 配置参数", c["method"]]
    if c.get("application"):
        out.append(("**如何使用**　" if c.get("group") == "人工智能" else "**研究用途**　") + c["application"])
    out += ["**适用边界**　" + c["limitations"], c.get("lookupNote")]
    if c.get("needsExternal") and c.get("inputs"):
        out.append("**复算所需数据**　" + c["inputs"])
    if extra:
        out += ["## 官方条目与读图细节", *extra]
    out.extend(supplements(c, archived=archived))
    return "\n\n".join(s for s in out if isinstance(s, str) and s.strip())


def reader_info(c: Row) -> Row:
    """Transient catalogue and attachments from the authorized original, never stored on a memory."""
    info = {k: c[k] for k in ("originalTitle", "reviewGroup", "group", "cardType", "kind", "term", "editedBatch",
                              "chart", "grid", "needsExternal", "signals", "bridge", "category") if k in c}
    info["related"] = [*c.get("related", []), *c.get("insight", {}).get("relatedTopics", [])]
    info["lookupNote"] = bool(c.get("lookupNote"))
    info["implementations"] = [{"name": f["name"]} for f in c.get("implementations", [])]
    info["variants"] = [{"title": v["title"]} for v in c.get("variants", [])]
    info["chartLessons"] = [{k: v for k, v in t.items() if k not in ("body", "eq")}
                            for t in c.get("chartLessons", [])]
    if c.get("insight"):
        info["derivation"] = c["insight"]["insight"]
    return info
