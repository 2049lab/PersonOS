"""Read original audio only for an explicit, recording-relative play command."""

from __future__ import annotations

import re
import subprocess
import tempfile
from pathlib import Path

import channels
import mcp
import project

MAX_BYTES = 8 * 1024 * 1024
MAX_MS = 2**63 - 1
MAX_PLAY_SECONDS = 20 * 60  # Watch recordings may return up to twenty minutes at once.


def recording_key(rid: str) -> str:
    return project.digest(rid)[:16]


def _recording(db, key):
    if not isinstance(key, str) or not re.fullmatch("[0-9a-f]{16}", key):
        raise mcp.Failure("unknown-recording")
    matches = [(rid, row) for rid, row, _ in project.cached(db, "recording") if recording_key(rid) == key]
    if len(matches) != 1:
        raise mcp.Failure("unknown-recording")
    rid, row = matches[0]
    if not isinstance(row, dict) or row.get("recording_id", rid) != rid:
        raise mcp.Failure("unknown-recording")
    # duration_ms sums available audio and excludes gaps in the recording clock.
    start, end = row.get("started_at"), row.get("ended_at")
    if start is not None and (type(start) is not int or not 0 <= start < MAX_MS):
        raise mcp.Failure("invalid-recording-time")
    if end is None:
        return rid, MAX_MS
    if start is None or type(end) is not int or not start < end <= MAX_MS:
        raise mcp.Failure("invalid-recording-time")
    return rid, end - start


def play(db, c, key: str, at_ms: int) -> None:
    if not channels.enabled(db, "audio"):
        raise mcp.Failure("audio-disabled")
    rid, limit = _recording(db, key)
    if type(at_ms) is not int or not 0 <= at_ms < limit:
        raise mcp.Failure("invalid-at-ms")
    if "audio:read" not in c.scopes or "play_audio" not in c.tools:
        raise mcp.Failure("scope-play_audio")

    data = c.call("play_audio", recording_id=rid, at_ms=at_ms)
    if not isinstance(data, dict) or "status" in data or data.get("recording_id") != rid:
        raise mcp.Failure("audio-not-available")
    start, end = data.get("start_ms"), data.get("end_ms")
    size, body = data.get("size_bytes"), data.get("audio")
    if (
        type(start) is not int
        or type(end) is not int
        or not 0 <= start <= at_ms < end <= limit
        or type(size) is not int
        or not isinstance(body, bytes)
        or not 0 < size <= MAX_BYTES
        or size != len(body)
    ):
        raise mcp.Failure("invalid-audio")

    # The server returns the whole original audio covering at_ms, without trimming.
    timeout = 60 + min((end - start) / 1000, MAX_PLAY_SECONDS)
    with tempfile.NamedTemporaryFile(suffix=".m4a") as clip:
        clip.write(body)
        clip.flush()
        try:
            subprocess.run(["/usr/bin/afplay", Path(clip.name)], check=True, timeout=timeout)
        except subprocess.TimeoutExpired as exc:
            raise mcp.Failure("playback-timeout") from exc
        except (subprocess.CalledProcessError, OSError) as exc:
            raise mcp.Failure("playback-failed") from exc
