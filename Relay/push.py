"""A metadata-only APNs provider. Each process reuses its HTTP/2 client and provider token."""
from __future__ import annotations

import os
import time
from pathlib import Path

import httpx
import jwt
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import load_pem_private_key


class Provider:
    def __init__(self) -> None:
        self.team = os.environ.get("APNS_TEAM_ID")
        self.key_id = os.environ.get("APNS_KEY_ID")
        self.topic = os.environ.get("APNS_TOPIC", "com.galapand.personos.context")
        environment = os.environ.get("APNS_SANDBOX", "1")
        if environment not in {"0", "1"}:
            raise ValueError("APNS_SANDBOX must be 1 for development or 0 for production")
        self.sandbox = environment == "1"
        path = os.environ.get("APNS_KEY_PATH")
        self.key = None
        if path or self.team or self.key_id:
            if not (self.team and self.key_id and path):
                raise ValueError("Provide APNS_TEAM_ID, APNS_KEY_ID and APNS_KEY_PATH together")
            key = load_pem_private_key(Path(path).read_bytes(), password=None)
            if not isinstance(key, ec.EllipticCurvePrivateKey) or not isinstance(key.curve, ec.SECP256R1):
                raise ValueError("Use an APNs token signing key")
            self.key = key
        self.http = httpx.AsyncClient(http2=True, timeout=6, trust_env=False, follow_redirects=False)
        self.token = ""
        self.issued = 0

    @property
    def available(self) -> bool:
        return self.key is not None

    async def close(self) -> None:
        await self.http.aclose()

    async def send(self, token: str, channel: str, ticket: str, expires: int) -> str:
        now = int(time.time())
        if expires <= now or not self.key:
            return "unavailable"
        if not self.token or now - self.issued >= 2700:
            self.token = jwt.encode({"iss": self.team, "iat": now}, self.key, algorithm="ES256",
                                    headers={"kid": self.key_id})
            self.issued = now
        host = "api.sandbox.push.apple.com" if self.sandbox else "api.push.apple.com"
        headers = {
            "authorization": f"bearer {self.token}", "apns-topic": self.topic,
            "apns-push-type": "alert", "apns-priority": "10", "apns-expiration": str(expires),
            "apns-collapse-id": ticket, "apns-id": ticket,
        }
        body = {
            "aps": {"alert": {"title": "PersonOS", "body": "Mac 有一条读取申请，请解锁核对。"},
                    "sound": "default", "category": "PERSONOS_APPROVAL", "content-available": 1,
                    "thread-id": "personos-approvals"},
            "personos_request": ticket, "personos_device": channel,
        }
        try:
            reply = await self.http.post(f"https://{host}/3/device/{token}", headers=headers, json=body)
        except httpx.HTTPError:
            return "unavailable"
        if reply.status_code == 200:
            return "accepted"
        if reply.status_code == 410:
            return "invalid"
        if reply.status_code == 400:
            try:
                if reply.json().get("reason") in {"BadDeviceToken", "DeviceTokenNotForTopic"}:
                    return "invalid"
            except (ValueError, AttributeError):
                pass
        return "unavailable"
