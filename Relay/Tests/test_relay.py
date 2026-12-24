"""No real device, cloud credentials or network calls."""
from __future__ import annotations

import asyncio
import json
import os
import tempfile
import time
import unittest
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

import httpx
import jwt
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import Encoding, NoEncryption, PrivateFormat
from fastapi import HTTPException
from fastapi.testclient import TestClient

from Relay.app import app
from Relay.push import Provider
from Relay.store import Store, digest

CHANNEL, MAC, PHONE = "a" * 64, "b" * 64, "c" * 64
BOX = "f" * 64
DEVICE = "d" * 64


class RelayTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(patch.dict(os.environ, {"PERSONOS_RELAY_DIR": directory.name}, clear=True))
        self.client = self.enterContext(TestClient(app))
        self.store: Store = app.state.store
        self.epoch = str(uuid.uuid4())
        self.ticket = str(uuid.uuid4())
        self.pair = {"mac": digest(MAC), "phone": digest(PHONE)}
        self.code = self.store.invite()
        self.assertEqual(self.post("enroll", self.code, self.pair).status_code, 200)

    def post(self, action, credential, body=None):
        return self.client.post(f"/v1/relay/{CHANNEL}/{action}", json=body or {},
                                headers={"Authorization": "Bearer " + credential})

    def start(self):
        self.assertEqual(self.post("start", MAC, {"epoch": self.epoch}).status_code, 200)

    def test_roles_and_single_use(self):
        self.assertEqual(self.post("enroll", self.code, self.pair).status_code, 403)
        for action in ["start", "listen", "reply", "finish", "pause", "revoke", "push"]:
            self.assertEqual(self.post(action, PHONE).status_code, 403)
        for action in ["device", "call", "session"]:
            self.assertEqual(self.post(action, MAC).status_code, 403)
        self.assertEqual(self.post("call", PHONE, {"query": "test"}).status_code, 400)
        self.assertEqual(self.post("start", MAC, {"epoch": "x" * 1100}).status_code, 413)

    def test_invitation_race(self):
        code = self.store.invite()

        def apply(index):
            try:
                self.store.enroll(f"{index:064x}", code, **self.pair)
                return 200
            except HTTPException as error:
                return error.status_code

        with ThreadPoolExecutor(4) as pool:
            self.assertEqual(sorted(pool.map(apply, range(4))), [200, 403, 403, 403])

    def test_lock_and_reconnect(self):
        self.assertEqual(self.post("session", PHONE).status_code, 409)
        self.start()
        self.store.submit(CHANNEL, self.epoch, self.ticket, BOX)
        self.assertEqual(self.post("pause", MAC, {"epoch": self.epoch}).status_code, 200)
        self.assertEqual(self.post("session", PHONE).status_code, 409)
        self.assertIsNone(self.store.take(CHANNEL, self.epoch))
        previous, self.epoch = self.epoch, str(uuid.uuid4())
        self.start()
        self.post("pause", MAC, {"epoch": previous})
        self.assertEqual(self.post("session", PHONE).json()["epoch"], self.epoch)
        old = {"epoch": previous, "id": self.ticket, "box": BOX}
        self.assertEqual(self.post("call", PHONE, old).status_code, 409)

    def test_one_reader_one_reply_and_atomic_detach(self):
        self.start()
        self.store.submit(CHANNEL, self.epoch, self.ticket, BOX)
        with ThreadPoolExecutor(4) as pool:
            packets = list(filter(None, pool.map(lambda _: self.store.take(CHANNEL, self.epoch), range(4))))
        self.assertEqual(len(packets), 1)
        self.assertEqual(self.post("finish", MAC, packets[0]).status_code, 200)
        self.assertEqual(self.post("session", PHONE).status_code, 403)
        self.assertEqual(self.post("start", MAC, {"epoch": self.epoch}).status_code, 403)
        self.store.clean()
        self.assertEqual(self.store.result(CHANNEL, self.epoch, self.ticket), BOX)
        self.store.drop(CHANNEL, self.epoch, self.ticket)
        with self.assertRaises(HTTPException):
            self.store.result(CHANNEL, self.epoch, self.ticket)

    def test_expiry_queue_limit_and_revocation(self):
        self.start()
        for i in range(8):
            self.store.submit(CHANNEL, self.epoch, str(i), BOX)
        with self.assertRaises(HTTPException) as raised:
            self.store.submit(CHANNEL, self.epoch, self.ticket, BOX)
        self.assertEqual(raised.exception.status_code, 429)
        with patch("Relay.store.time.time", return_value=time.time() + 23):
            self.store.clean()
            self.assertIsNone(self.store.take(CHANNEL, self.epoch))
        self.assertEqual(self.post("revoke", MAC).status_code, 200)
        self.assertEqual(self.post("session", PHONE).status_code, 403)

    def test_push_registration_and_invalid_token(self):
        registration = {"token": DEVICE, "sandbox": True}
        self.assertEqual(self.post("device", PHONE, registration).status_code, 503)
        self.start()
        with patch.object(app.state.provider, "key", object()), patch.object(
                app.state.provider, "send", return_value="invalid") as send:
            self.assertEqual(self.post("device", PHONE, dict(registration, sandbox=False)).status_code, 503)
            self.assertEqual(self.post("device", PHONE, registration).status_code, 200)
            push = {"id": self.ticket, "expires": int(time.time()) + 85}
            self.assertEqual(self.post("push", MAC, dict(push, expires=1)).status_code, 410)
            self.assertFalse(self.post("push", MAC, push).json()["pushEnabled"])
            send.assert_awaited_once_with(DEVICE, CHANNEL, self.ticket, push["expires"])
            self.assertIsNone(self.store.authorize(CHANNEL, PHONE, "phone")["token"])
            self.post("device", PHONE, registration)
            self.assertEqual(self.post("push", MAC, push).status_code, 409)
        self.assertEqual(self.post("device", PHONE, {"sandbox": True}).status_code, 200)
        self.assertIsNone(self.store.authorize(CHANNEL, PHONE, "phone")["token"])

    def test_ambiguous_push_environment_never_selects_production(self):
        with patch.dict(os.environ, APNS_SANDBOX="development"):
            with self.assertRaises(ValueError):
                Provider()

    def test_provider_http_contract(self):
        key = ec.generate_private_key(ec.SECP256R1())
        path = self.store.path.parent / "temp.pem"
        path.write_bytes(key.private_bytes(Encoding.PEM, PrivateFormat.PKCS8, NoEncryption()))
        expires = int(time.time()) + 70

        def mock(request):
            self.assertEqual(str(request.url), "https://api.sandbox.push.apple.com/3/device/" + DEVICE)
            self.assertEqual(request.headers["apns-expiration"], str(expires))
            self.assertEqual(request.headers["apns-topic"], "com.galapand.personos.context")
            self.assertEqual(request.headers["apns-push-type"], "alert")
            auth = request.headers["authorization"].removeprefix("bearer ")
            self.assertEqual(jwt.decode(auth, key.public_key(), algorithms=["ES256"])["iss"], "FAKETEAM")
            payload = json.loads(request.content)
            self.assertEqual(set(payload), {"aps", "personos_device", "personos_request"})
            self.assertEqual(payload["aps"]["category"], "PERSONOS_APPROVAL")
            self.assertEqual(payload["personos_device"], CHANNEL)
            self.assertEqual(payload["personos_request"], self.ticket)
            return httpx.Response(200)

        async def send():
            provider = Provider()
            await provider.close()
            async with httpx.AsyncClient(transport=httpx.MockTransport(mock)) as http:
                provider.http = http
                self.assertEqual(await provider.send(DEVICE, CHANNEL, self.ticket, expires), "accepted")

        with patch.dict(os.environ, APNS_TEAM_ID="FAKETEAM", APNS_KEY_ID="FAKEKEY", APNS_KEY_PATH=str(path)):
            asyncio.run(send())


if __name__ == "__main__":
    unittest.main()
