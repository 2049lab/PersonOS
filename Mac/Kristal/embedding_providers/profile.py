"""Immutable GGUF preprocessing contract. The path is not the vector space identity."""
from __future__ import annotations

import hashlib
import json
import re
from dataclasses import asdict, dataclass
from pathlib import PurePosixPath
from string import Formatter

from . import DEFAULT_MARGIN, DEFAULT_MINIMUM

BUNDLED = "qwen3-embedding-0.6b-q8-b13800"
_BUNDLED_ID = "qwen3-embedding-0.6b-q8_0-06507c7b-last-512-v1"


def _template(value: str, query: bool) -> None:
    if not isinstance(value, str) or len(value) > 2048 or "\0" in value:
        raise ValueError("Invalid prompt template")
    names = []
    for _, name, spec, conversion in Formatter().parse(value):
        if name is None:
            continue
        if spec or conversion or name not in (("text", "instruction") if query else ("text",)):
            raise ValueError("Unknown prompt field")
        names.append(name)
    if names.count("text") != 1 or names.count("instruction") > 1:
        raise ValueError("Expected one text placeholder")


@dataclass(frozen=True)
class Profile:
    """Immutable GGUF and scoring options for Runtime/embeddings.json.

    Optional fields such as `"minimum": 0.38, "margin": 0.12` select cosine
    scores of at least 0.38 within 0.12 of the best eligible vector. Both
    accept finite numbers from 0 to 1. Recalibration reuses stored vectors.
    """

    model: str
    sha256: str
    dimensions: int
    projection: int
    pooling: str = "mean"
    query_template: str = "{text}"
    document_template: str = "{text}"
    minimum: float = DEFAULT_MINIMUM
    margin: float = DEFAULT_MARGIN

    @classmethod
    def load(cls, options: dict) -> Profile:
        if "projection" not in options:
            options = dict(options, projection=options.get("dimensions"))
        profile = cls(**options)
        if (not isinstance(profile.model, str) or "\0" in profile.model or ":" in profile.model
                or not profile.model.endswith(".gguf") or len(profile.model) > 1024
                or PurePosixPath(profile.model).is_absolute() or ".." in PurePosixPath(profile.model).parts
                or not re.fullmatch("[0-9a-f]{64}", profile.sha256)
                or type(profile.dimensions) is not int or type(profile.projection) is not int
                or not 1 <= profile.projection <= profile.dimensions <= 8192
                or profile.pooling not in ("last", "mean", "cls")):
            raise ValueError("Invalid GGUF profile")
        if any(type(v) not in (float, int) or not 0 <= v <= 1 for v in (profile.minimum, profile.margin)):
            raise ValueError("Invalid embedding score threshold")
        _template(profile.query_template, True)
        _template(profile.document_template, False)
        return profile

    @property
    def model_id(self) -> str:
        if self is DEFAULT:
            return _BUNDLED_ID
        semantic = asdict(self)
        del semantic["model"], semantic["minimum"], semantic["margin"]
        manifest = json.dumps(semantic, sort_keys=True, separators=(",", ":")).encode()
        return "llama-cpp-v1-" + hashlib.sha256(manifest).hexdigest()

    def render(self, text: str, query: bool, instruction: str) -> str:
        if not query:
            return self.document_template.format(text=text)
        if self is DEFAULT and not instruction:
            return f"Query: {text}"
        return self.query_template.format(text=text, instruction=instruction)


DEFAULT = Profile(f"{BUNDLED}/model.gguf",
                  "06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439",
                  1024, 512, "last", "Instruct: {instruction}\nQuery: {text}")
