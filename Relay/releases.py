"""Optional read-only release hints for a private network, independent of the pairing relay."""
from __future__ import annotations

import asyncio
import os
from pathlib import Path
from typing import Literal

from fastapi import FastAPI
from fastapi.responses import StreamingResponse

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


def current(path: Path) -> int | None:
    try:
        with path.open("rb") as stream:
            value = stream.read(22).removesuffix(b"\n")
    except OSError:
        return None
    if not 0 < len(value) <= 20 or not value.isdigit() or value.startswith(b"0"):
        return None
    number = int(value)
    return number if number < 2 ** 64 else None


async def changes(path: Path):
    previous = None
    while True:
        build = await asyncio.to_thread(current, path)
        if build and build != previous:
            yield f"data: {build}\n\n"
            previous = build
        else:
            yield ": heartbeat\n\n"
        await asyncio.sleep(10)


@app.get("/v1/releases/{channel}")
async def stream(channel: Literal["stable", "preview"]):
    directory = Path(os.environ["PERSONOS_RELEASE_NOTICES"])
    return StreamingResponse(
        changes(directory / channel), media_type="text/event-stream",
        headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"},
    )
