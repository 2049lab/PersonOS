"""Exercise the real APNs formatter against a process-local synthetic iPhone inbox."""
from __future__ import annotations

import json

import httpx
from cryptography.hazmat.primitives.asymmetric import ec
from fastapi import HTTPException

from Relay import app as service

app = service.app
inbox: dict[str, dict] = {}


def collect(request: httpx.Request) -> httpx.Response:
    if str(request.url) != "https://api.sandbox.push.apple.com/3/device/" + ("a1" * 32):
        return httpx.Response(400, json={"reason": "BadDeviceToken"})
    body = json.loads(request.content)
    ticket = body["personos_request"]
    assert set(body) == {"aps", "personos_request", "personos_device"}
    assert body["aps"]["category"] == "PERSONOS_APPROVAL"
    assert request.headers["apns-id"] == ticket
    assert ticket not in inbox
    inbox[ticket] = body
    return httpx.Response(200)


class FixtureProvider(service.Provider):
    def __init__(self):
        self.team = self.key_id = "TEST"
        self.topic = "com.galapand.personos.context"
        self.sandbox = True
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.http = httpx.AsyncClient(transport=httpx.MockTransport(collect))
        self.token = ""
        self.issued = 0


service.Provider = FixtureProvider


@app.get("/test-inbox/{ticket}")
async def notification(ticket: str):
    if ticket not in inbox:
        raise HTTPException(404)
    return inbox[ticket]
