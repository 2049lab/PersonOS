"""Contract for local, code-registered embedding providers."""
from __future__ import annotations

import os
import stat
from pathlib import Path
from typing import Protocol

DEFAULT_MINIMUM = 0.56
DEFAULT_MARGIN = 0.05


class Embedder(Protocol):
    """model_id must identify the complete vector space, including preprocessing."""

    provider: str
    model_id: str
    dim: int
    minimum: float
    margin: float
    configuration_error: str | None

    @property
    def installed(self) -> bool: ...
    def verify(self) -> bool: ...
    def warm(self) -> bool: ...
    def embed(self, texts: list[str], *, query: bool = False, instruct: str = "") -> list[list[float]]: ...
    def close(self) -> None: ...


def signature(info: os.stat_result) -> tuple[int, ...]:
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022
            or info.st_nlink != 1):
        raise ValueError("Expected an owner-controlled file")
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def identity(path: Path) -> tuple[int, ...] | None:
    try:
        return signature(path.lstat())
    except FileNotFoundError:
        return None


class TextOnly:
    provider = "none"
    model_id = "disabled"
    dim = 1  # The storage backend requires a positive width even during withdrawals.
    minimum = DEFAULT_MINIMUM
    margin = DEFAULT_MARGIN
    installed = default = False

    def __init__(self, error: str | None = None):
        self.configuration_error = error

    def verify(self) -> bool:
        return False

    def warm(self) -> bool:
        return False

    def embed(self, texts, *, query=False, instruct=""):
        raise RuntimeError("Vector retrieval disabled")

    def close(self) -> None:
        pass
