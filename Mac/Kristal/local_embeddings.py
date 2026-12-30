"""Choose one local encoder for all readers and writers. See docs/shared-retrieval.md."""
from __future__ import annotations

import json
import os
import re
from pathlib import Path
from typing import Callable

from embedding_providers import Embedder, TextOnly, signature
from embedding_providers.llama_cpp import LlamaCpp

Factory = Callable[[Path, dict], Embedder]
_PROVIDERS: dict[str, Factory] = {}
_MAX_PROFILE = 16384


def register_provider(name: str, factory: Factory) -> None:
    """Register trusted application code at startup. Profiles cannot import modules."""
    if (not re.fullmatch(r"[a-z][a-z0-9_]{0,63}", name) or name in ("none", "llama_cpp")
            or name in _PROVIDERS or not callable(factory)):
        raise ValueError("Invalid or duplicate embedding provider")
    _PROVIDERS[name] = factory


def _unique(pairs):
    result = dict(pairs)
    if len(pairs) != len(result):
        raise ValueError("Duplicate embedding option")
    return result


def _profile(path: Path):
    if path.parent.is_symlink():
        raise ValueError("Unexpected runtime link")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return {}, None
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(stream.fileno())
        stamp = signature(info)
        if info.st_size > _MAX_PROFILE:
            raise ValueError("Embedding profile too large")
        data = json.loads(stream.read(_MAX_PROFILE + 1), object_pairs_hook=_unique)
        if not isinstance(data, dict) or type(data.get("version")) is not int or data.pop("version") != 1:
            raise ValueError("Invalid embedding profile version")
        return data, stamp


def LocalEmbeddings(support: Path) -> Embedder:
    """Return text-only capabilities on an invalid explicit profile, never a different model."""
    try:
        options, stamp = _profile(support / "Runtime/embeddings.json")
        provider = options.pop("provider", None) if stamp is not None else "llama_cpp"
        if provider == "none" and not options:
            return TextOnly()
        if provider == "llama_cpp":
            return LlamaCpp(support, options, stamp)
        if isinstance(provider, str) and provider in _PROVIDERS:
            return _PROVIDERS[provider](support, options)
    except (OSError, ValueError, TypeError, RecursionError):
        pass
    return TextOnly("Invalid local embedding profile")
