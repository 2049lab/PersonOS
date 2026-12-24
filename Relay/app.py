"""Private PersonOS rendezvous server. Run behind a trusted HTTPS reverse proxy."""
from __future__ import annotations

import asyncio
import contextlib
import logging
import sqlite3
import time
from typing import Annotated, Literal

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field, ValidationError

from .push import Provider
from .store import Store, directory

Hex = Annotated[str, Field(pattern="^[0-9a-f]{64}$")]
Identifier = Annotated[str, Field(pattern="^[A-F0-9a-f]{8}(-[A-F0-9a-f]{4}){3}-[A-F0-9a-f]{12}$")]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


class Pair(Input):
    mac: Hex
    phone: Hex


class Epoch(Input):
    epoch: Identifier


class Message(Epoch):
    id: Identifier
    box: Annotated[str, Field(pattern="^[A-Za-z0-9+/]{38,}={0,2}$")]


class Device(Input):
    sandbox: bool
    token: Annotated[str, Field(pattern="^([0-9a-f]{2}){16,128}$")] | None = None


class Push(Input):
    id: Identifier
    expires: int


async def sweep(store: Store) -> None:
    while True:
        try:
            await asyncio.to_thread(store.clean)
        except sqlite3.OperationalError:
            logging.getLogger(__name__).exception("Mailbox cleanup deferred")
        await asyncio.sleep(20)


@contextlib.asynccontextmanager
async def lifespan(app: FastAPI):
    store = app.state.store = Store(directory())
    provider = app.state.provider = Provider()
    cleanup = asyncio.create_task(sweep(store))
    try:
        yield
    finally:
        cleanup.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await cleanup
        await provider.close()


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
app.router.redirect_slashes = False


@app.get("/livez")
async def live():
    return {"ok": True}


async def body(request: Request, limit: int) -> bytearray:
    data = bytearray()
    async for chunk in request.stream():
        if len(data) + len(chunk) > limit:
            raise HTTPException(413)
        data.extend(chunk)
    return data


Operation = Literal["enroll", "start", "listen", "pause", "finish", "revoke", "session", "call", "reply", "device", "push"]


@app.post("/v1/relay/{channel}/{action}")
async def handle(request: Request, channel: Hex, action: Operation):
    store: Store = request.app.state.store
    provider: Provider = request.app.state.provider
    scheme, _, token = request.headers.get("Authorization", "").partition(" ")
    if scheme != "Bearer" or not token.isascii() or not 32 <= len(token) <= 128:
        raise HTTPException(403)
    if request.headers.get("content-type", "").split(";")[0] != "application/json":
        raise HTTPException(415)
    role = "phone" if action in {"session", "device", "call"} else "mac"
    if action != "enroll":
        state = await asyncio.to_thread(store.authorize, channel, token, role)
    limit = {"reply": 15 * 1024 * 1024, "call": 192 * 1024}.get(action, 1024)
    raw = await body(request, limit)

    def ok(**extra):
        return JSONResponse({"ok": True, **extra}, headers={"Cache-Control": "no-store"})

    def presence(**extra):
        return ok(pushAvailable=provider.available, pushEnabled=bool(state["token"]), **extra)

    try:
        if action == "enroll":
            pair = Pair.model_validate_json(raw)
            await asyncio.to_thread(store.enroll, channel, token, pair.mac, pair.phone)
            return ok(pushAvailable=provider.available)
        if action == "revoke":
            await asyncio.to_thread(store.revoke, channel)
            return ok()
        if action == "pause":
            await asyncio.to_thread(store.pause, channel, Epoch.model_validate_json(raw).epoch)
            return ok()
        if action == "session":
            if not state["epoch"] or state["seen"] < time.time() - 24:
                raise HTTPException(409)
            return ok(epoch=state["epoch"])
        if action in {"listen", "start"}:
            epoch = Epoch.model_validate_json(raw).epoch
            await asyncio.to_thread(store.heartbeat, channel, epoch, action == "start")
            if action == "start":
                return presence()
            until = time.monotonic() + 11
            while time.monotonic() < until and not await request.is_disconnected():
                item = await asyncio.to_thread(store.take, channel, epoch)
                if item:
                    return presence(packet=item)
                await asyncio.sleep(0.18)
            return presence()
        if action in {"call", "reply", "finish"}:
            msg = Message.model_validate_json(raw)
            if action != "call":
                await asyncio.to_thread(store.answer, channel, msg.epoch, msg.id, msg.box, action == "finish")
                return ok()
            await asyncio.to_thread(store.submit, channel, msg.epoch, msg.id, msg.box)
            try:
                until = time.monotonic() + 19
                while time.monotonic() < until and not await request.is_disconnected():
                    response = await asyncio.to_thread(store.result, channel, msg.epoch, msg.id)
                    if response:
                        return ok(packet={"id": msg.id, "epoch": msg.epoch, "box": response})
                    await asyncio.sleep(0.1)
                raise HTTPException(504)
            finally:
                await asyncio.to_thread(store.drop, channel, msg.epoch, msg.id)
        if action == "device":
            device = Device.model_validate_json(raw)
            if device.token and (not provider.available or provider.sandbox != device.sandbox):
                raise HTTPException(503)
            await asyncio.to_thread(store.register, channel, device.token)
            return ok()
        push = Push.model_validate_json(raw)
        if not time.time() < push.expires <= time.time() + 120:
            raise HTTPException(410)
        device_token = await asyncio.to_thread(store.push, channel, push.id, push.expires)
        if not device_token:
            return ok(pushAvailable=provider.available, pushEnabled=False)
        result = await provider.send(device_token, channel, push.id, push.expires)
        if result == "invalid":
            await asyncio.to_thread(store.unregister, channel, device_token)
            return ok(pushAvailable=provider.available, pushEnabled=False)
        if result != "accepted":
            raise HTTPException(503)
        return presence()
    except ValidationError:
        raise HTTPException(400) from None
