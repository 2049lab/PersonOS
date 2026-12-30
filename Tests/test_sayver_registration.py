"""Verify consent continuity using only fake credentials and loopback callbacks."""

from __future__ import annotations

import io
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
from copy import deepcopy
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import urlopen

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts/sayver"))
import channels
import collect
import main
import mcp

ORIGIN = "https://example.org"
URI = ORIGIN + "/register/public-test"
RESOURCE = ORIGIN + "/mcp"


class Consent(unittest.TestCase):
    def setUp(self):
        self.store = {}
        self.requests = []
        self.get_after_loss = None
        self.reply = {}
        self.denied = False
        self.approved = None
        self.pkce = ["S256"]
        self.subject = "original"
        self.zone = "America/New_York"
        self.pool = self.enterContext(ThreadPoolExecutor(max_workers=1))
        self.enterContext(redirect_stdout(io.StringIO()))
        self.enterContext(patch.object(mcp, "vault", self.vault))
        self.enterContext(patch.object(mcp, "send", self.send))
        self.enterContext(patch.object(mcp.subprocess, "run", self.browser))
        self.enterContext(patch.object(mcp.time, "sleep", lambda _: None))

    def vault(self, operation, data=None):
        if operation == "store":
            self.store = deepcopy(data)
        else:
            self.assertEqual(operation, "load")
            return deepcopy(self.store)

    def send(self, url, body, **kw):
        self.requests.append((url, deepcopy(body), kw))
        if url == URI and body is None:
            return deepcopy(self.server)
        if url == RESOURCE and body is None:
            challenge = (
                'Bearer resource_metadata="'
                + ORIGIN
                + '/.well-known/oauth-protected-resource/mcp", scope="'
                + kw["headers"]["Sayver-Scopes"]
                + '"'
            )
            raise HTTPError(url, 401, "consent", {"WWW-Authenticate": challenge}, None)
        if url.endswith("/.well-known/oauth-authorization-server"):
            return dict(
                issuer=ORIGIN,
                authorization_endpoint=ORIGIN + "/authorize",
                token_endpoint=ORIGIN + "/token",
                registration_endpoint=ORIGIN + "/register",
                code_challenge_methods_supported=self.pkce,
            )
        if body is None:
            return dict(resource=RESOURCE, authorization_servers=[ORIGIN + "/"])
        if url == ORIGIN + "/register":
            self.initial = dict(body, client_id="public-test", client_name="Registered PersonOS")
            self.server = dict(
                self.initial, registration_client_uri=URI, registration_access_token="management1"
            )
            return deepcopy(self.server)
        if url == URI:
            if isinstance(self.reply, Exception):
                if self.get_after_loss:
                    self.server.update(self.get_after_loss)
                raise self.reply
            self.server = {
                **body,
                "registration_client_uri": URI,
                "registration_access_token": "management2",
                **self.reply,
            }
            return deepcopy(self.server)
        if url == ORIGIN + "/token":
            return dict(
                access_token="read-" + self.scope,
                refresh_token="refresh",
                scope=self.approved if self.approved is not None else self.scope,
                expires_in=900,
            )
        self.assertEqual(url, RESOURCE)
        meta = dict(
            subject=self.subject, scopes=(self.approved or self.scope).split(), timezone=self.zone
        )
        return dict(
            id=body.get("id"),
            result=dict(protocolVersion="2025-11-25", tools=[], _meta={"ai.sayver/connection": meta}),
        )

    def browser(self, args, **kwargs):
        query = parse_qs(urlsplit(args[1]).query)
        self.scope = query["scope"][0]
        self.assertEqual(query["client_id"], ["public-test"])
        response = dict(state=query["state"][0], iss=ORIGIN)
        response.update(dict(error="access_denied") if self.denied else dict(code="fake-code"))
        target = query["redirect_uri"][0] + "?" + urlencode(response)

        def visit():
            with urlopen(target, timeout=3) as r:
                return r.status

        self.visited = self.pool.submit(visit)

    def start(self):
        mcp.login("example.org", {"events:read"})
        self.assertEqual(self.visited.result(timeout=5), 200)
        self.requests.clear()

    def switch(self):
        return mcp.login(
            "example.org",
            {"letters:read"},
            previous=deepcopy(self.store),
            expected=[RESOURCE, "public-test", "original", 1],
        )

    def test_timezone_is_not_a_grant_scope(self):
        self.start()
        self.assertEqual(mcp.Client().zone, self.zone)
        for zone in (None, "", 3, [], "/invalid", "Unknown/Zone"):
            self.zone = zone
            with self.subTest(zone=zone), self.assertRaisesRegex(mcp.Failure, "invalid-timezone") as error:
                mcp.Client()
            self.assertNotIsInstance(error.exception, mcp.Reauthorize)
        self.zone = "UTC"
        self.approved = "letters:read"
        with self.assertRaisesRegex(mcp.Reauthorize, "scope-mismatch"):
            mcp.Client()

    def test_full_request_allows_phone_subset_without_elevating_on_renew(self):
        from contextlib import closing

        with tempfile.TemporaryDirectory() as tmp, closing(collect.open_store(Path(tmp) / "sync")) as db:
            self.approved = "letters:read"
            main.authorize(db, "example.org", None)
            self.assertEqual(len(self.scope.split()), 10)
            self.assertEqual(self.store["scopes"], ["letters:read"])
            self.assertEqual(mcp.Client().scopes, {"letters:read"})
            self.assertEqual(channels.scopes(db), {"events:read"})
            self.assertFalse(channels.enabled(db, "todo"))
            self.requests.clear()
            collect.mark(db, "grant", [RESOURCE, "public-test", "original", 1])
            main.authorize(db, "example.org", deepcopy(self.store))
            self.assertEqual(self.scope, "letters:read")
            self.assertFalse(
                any(kw.get("method") == "PUT" or url.endswith("/register") for url, _, kw in self.requests)
            )

    def test_explicit_minimal_request_does_not_expand(self):
        from contextlib import closing

        with tempfile.TemporaryDirectory() as tmp, closing(collect.open_store(Path(tmp) / "sync")) as db:
            main.authorize(db, "example.org", None, access="selected")
            self.assertEqual(self.scope, "events:read")
            self.assertEqual(self.store["scopes"], ["events:read"])

    def test_missing_pkce_support_blocks_registration(self):
        for methods in (None, [], ["plain"]):
            self.pkce = methods
            with self.subTest(methods=methods), self.assertRaisesRegex(mcp.Failure, "pkce"):
                self.start()
            self.assertFalse(any(r[0].endswith("/register") for r in self.requests))

    def test_never_accept_an_empty_or_broader_grant(self):
        for scope in ("", "events:read audio:read", "letters:read"):
            self.approved = scope
            with self.subTest(scope=scope), self.assertRaisesRegex(mcp.Reauthorize, "scope-mismatch"):
                self.start()
            self.assertFalse(self.store)

    def test_scope_change_uses_original_registration_and_rechecks_identity(self):
        self.start()
        self.switch()
        self.assertEqual(self.scope, "letters:read")
        updates = [(url, data, kw) for url, data, kw in self.requests if kw.get("method") == "PUT"]
        self.assertEqual(
            updates,
            [
                (
                    URI,
                    dict(self.initial, scope="letters:read"),
                    dict(method="PUT", headers={"Authorization": "Bearer management1"}),
                )
            ],
        )
        for url, body, kw in self.requests:
            if url != URI:
                self.assertNotIn("management", str((url, body, kw)))
        self.assertNotIn(ORIGIN + "/register", [r[0] for r in self.requests])
        self.assertEqual(self.store["scopes"], ["letters:read"])
        self.assertEqual(self.store["registration"]["registration_access_token"], "management2")
        self.assertEqual(self.store["access"], "read-letters:read")
        self.assertEqual(self.requests[-1][1]["method"], "tools/list")

    def test_denial_keeps_only_management_token_until_consent(self):
        self.start()
        self.denied = True
        with self.assertRaisesRegex(mcp.Reauthorize, "declined"):
            self.switch()
        self.assertEqual(self.store["scopes"], [])
        self.assertNotIn("access", self.store)
        self.assertEqual(self.store["registration"]["registration_access_token"], "management2")
        self.assertFalse(any(r[0] in (RESOURCE, ORIGIN + "/token") and r[1] for r in self.requests))
        self.requests.clear()
        self.denied = False
        self.switch()
        self.assertFalse(any(r[2].get("method") == "PUT" for r in self.requests))

    def test_declined_scope_change_removes_stale_permissions_from_settings(self):
        self.start()
        self.denied = True
        with tempfile.TemporaryDirectory() as tmp:
            db = collect.open_store(Path(tmp) / "sync")
            try:
                collect.mark(db, "grant", [RESOURCE, "public-test", "original", 1])
                collect.mark(db, "disabled", sorted(set(channels.GROUPS) - {"letter"}))
                collect.mark(
                    db,
                    "mcp_capabilities",
                    dict(
                        tools=["read_records", "list_days"],
                        scopes=["events:read"],
                        records=["events"],
                        memory=[],
                    ),
                )
                db.commit()
                self.assertTrue(channels.supported(channels.capabilities(db), "event"))
                with self.assertRaisesRegex(mcp.Reauthorize, "declined"):
                    main.authorize(db, "example.org", deepcopy(self.store), access="selected")
                self.assertFalse(any(row["available"] for row in channels.group_choices(db)))
                self.assertEqual(collect.pinned(db)[2], "original")
                self.assertEqual(channels.scopes(db), {"letters:read"})
            finally:
                db.close()

    def test_new_account_or_missing_subject_cannot_replace_the_read_grant(self):
        self.start()
        for subject in ("other", None, ""):
            self.subject = subject
            with self.subTest(subject=subject), self.assertRaisesRegex(mcp.Failure, "account-mismatch"):
                self.switch()
            self.assertNotIn("access", self.store)
        self.assertFalse(any((r[1] or {}).get("method") == "tools/call" for r in self.requests))

    def test_no_new_client_when_management_credential_missing_or_expired(self):
        self.start()
        original = deepcopy(self.store)
        for code in (401, 403, 404, 410):
            self.reply = HTTPError(URI, code, "expired", {}, None)
            with self.subTest(code=code), self.assertRaisesRegex(mcp.Reauthorize, "registration-unavailable"):
                self.switch()
            self.assertEqual(original, self.store)
        self.store.pop("registration")
        with self.assertRaisesRegex(mcp.Reauthorize, "registration-unavailable"):
            self.switch()
        self.assertFalse(any(r[0] in (ORIGIN + "/register", ORIGIN + "/token") for r in self.requests))

    def test_registration_credentials_never_sent_to_another_host_or_endpoint(self):
        self.start()
        for url in (
            "https://other.example.org/register/public-test",
            ORIGIN + "/token",
            URI + "?bad=1",
            URI + "/..",
        ):
            self.store["registration"]["registration_client_uri"] = url
            with self.subTest(url=url), self.assertRaises(mcp.Failure):
                self.switch()
        self.assertFalse(any("management" in str(r) for r in self.requests))

    def test_reject_modified_callback_client_or_permissions(self):
        self.start()
        original = deepcopy(self.server)
        for field, value in (
            ("redirect_uris", ["https://example.org"]),
            ("client_id", "another"),
            ("scope", "todos:read letters:read"),
            ("registration_client_uri", ORIGIN + "/mcp"),
        ):
            self.server = deepcopy(original)
            self.reply = {field: value}
            with self.subTest(field=field), self.assertRaises(mcp.Failure):
                self.switch()
        self.assertFalse(any(r[0] in (ORIGIN + "/register", ORIGIN + "/token") for r in self.requests))

    def test_lost_put_response_is_read_back_without_second_write(self):
        self.start()
        self.reply = TimeoutError()
        self.get_after_loss = {"scope": "letters:read"}
        self.switch()
        self.assertEqual(self.store["scopes"], ["letters:read"])
        calls = [kw.get("method", "GET") for url, _, kw in self.requests if url == URI]
        self.assertEqual(calls, ["GET", "PUT", "GET"])

    def test_conflict_with_another_scope_stops_before_browser(self):
        self.start()
        self.reply = HTTPError(URI, 409, "concurrent", {}, None)
        self.get_after_loss = {"scope": "portrait:read"}
        with self.assertRaisesRegex(mcp.Failure, "registration-mismatch"):
            self.switch()
        self.assertFalse(any(url in (ORIGIN + "/token", RESOURCE) and body for url, body, _ in self.requests))
        self.assertEqual(sum(kw.get("method") == "PUT" for _, _, kw in self.requests), 1)

    def test_wrong_subject_cannot_be_relinked_via_a_matching_record(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = collect.open_store(Path(tmp) / "sync")
            try:
                from types import SimpleNamespace

                client = SimpleNamespace(
                    grant=dict(resource=RESOURCE, client_id="public-test", issued=2),
                    subject="other",
                    scopes={"events:read"},
                    tools=set(),
                    inputs={},
                )
                collect.mark(db, "grant", [RESOURCE, "public-test", "original", 1])
                collect.mark(db, "account", "local")
                with (
                    patch.object(collect, "legacy", return_value=("local", [], [])),
                    patch.object(collect, "verify_link") as link,
                ):
                    with self.assertRaisesRegex(mcp.Failure, "account-mismatch"):
                        collect.bind(db, client)
                    link.assert_not_called()
            finally:
                db.close()


if __name__ == "__main__":
    unittest.main()
