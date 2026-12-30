"""Private credentials for explicitly authorized model work. See docs/session-memory.md."""

from __future__ import annotations

import errno
import hashlib
import json
import os
import stat
from pathlib import Path
from urllib.parse import urlsplit


def legacy_path() -> Path:
    return Path.home() / ".config/maas/config.json"


def _absolute(value: str) -> Path:
    if not isinstance(value, str) or not Path(value).is_absolute():
        raise ValueError("Expected an absolute model configuration path")
    return Path(value)


def bound_path(route: dict) -> Path:
    # Pre-migration routes pin only the endpoint and model. A running worker
    # must never switch credentials simply because its environment changed.
    return _absolute(route["config"]) if "config" in route else legacy_path()


def config_path(previous: dict | None = None) -> Path:
    if "PERSONOS_MODEL_CONFIG" in os.environ:
        return _absolute(os.environ["PERSONOS_MODEL_CONFIG"])
    if previous is not None:
        return bound_path(previous)
    return Path.home() / ".config/personos/model.json"


def snapshot_path() -> Path:
    # Existing snapshot approvals pin the service digest, with no stored path.
    # An explicit override or an invalid default must always fail closed.
    path = config_path()
    if "PERSONOS_MODEL_CONFIG" not in os.environ:
        try:
            path.lstat()
        except FileNotFoundError:
            if legacy_path().is_file():
                return legacy_path()
    return path


def private(path: Path) -> dict:
    # Validate the opened descriptor so a concurrent replacement cannot change
    # the file between checking its permissions and reading its contents.
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError as error:
        if error.errno == errno.ELOOP:
            raise PermissionError("Private model configuration required") from error
        raise
    with os.fdopen(descriptor, "rb") as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise PermissionError("Private model configuration required")
        value = json.load(stream)
    if not isinstance(value, dict):
        raise ValueError("Expected a model configuration object")
    return value


def credentials(path: Path, route: dict) -> tuple[str, str]:
    cfg = private(path)
    url, key = cfg["chat_url"], cfg["api_key"]
    if not isinstance(url, str) or not isinstance(key, str) or not key.strip():
        raise ValueError("Expected a model URL and API key")
    address = urlsplit(url)
    if (
        address.scheme != "https"
        or not address.hostname
        or address.username is not None
        or address.password is not None
        or any(c in url for c in "?#\\")
        or any(ord(c) <= 32 or ord(c) == 127 for c in url)
        or address.port == 0
        or not address.path.endswith("/chat/completions")
        or route["endpoint"] != hashlib.sha256(url.encode()).hexdigest()
    ):
        raise PermissionError("Model endpoint changed")
    return url, key
