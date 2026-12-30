"""One app-owned session job. Only the parent pipe can supply a credential."""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import select
import sqlite3
import stat
import sys
from contextlib import closing
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit
from uuid import UUID

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parents[1] / "Mac/Kristal")]

import maas
from session_readings import checked_route

MAX_REQUEST = 32768
LOCAL_FIELDS = {"action", "support", "archive", "generation"}
REMOTE_FIELDS = {"model", "modelID", "endpoint", "apiKey", "history", "l3"}
CODEX_FIELDS = REMOTE_FIELDS - {"apiKey"} | {"provider"}
COUNTS = ("l1_sessions", "l2_sessions", "features_pending", "empty", "pending", "blocked",
          "parts", "ready", "retry", "transport_waiting", "l1_only")
STAGES = ("l3", "paths", "structure", "assignments")
OUTCOMES = ("history", "screened", "done", "pending", "invalid")


class Refused(Exception):
    """Only fixed codes from the private worker's protocol cross the process boundary."""


def registry(db):
    return dict(db.execute("""
        select key,value from policy where key in ('agents','chat') or
        (key glob 'session_memory_*' and key!='session_memory_paused')
    """))


def readonly(path):
    if path.is_symlink() or not path.is_file():
        raise PermissionError()
    return sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=maas.WRITE_TIMEOUT)


def root(value):
    if not isinstance(value, str) or not Path(value).is_absolute() or ".." in Path(value).parts:
        raise Refused("invalid_request")
    path = Path(value)
    if path.is_symlink():
        raise PermissionError()
    return path


def validate_endpoint(url):
    if not isinstance(url, str) or not url.isascii() or any(c.isspace() for c in url):
        raise Refused("invalid_request")
    address = urlsplit(url)
    if (
        address.scheme != "https" or not address.hostname or address.username is not None
        or address.password is not None or address.port == 0 or address.query or address.fragment
        or not address.path.endswith("/chat/completions") or any(c in url for c in "\\?#")
        or any(ord(c) < 32 or ord(c) == 127 for c in url)
    ):
        raise Refused("invalid_request")


def marker(path, enabled):
    if not enabled:
        path.unlink(missing_ok=True)
        return
    try:
        info = path.lstat()
    except FileNotFoundError:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        os.close(fd)
        return
    if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid()
            or info.st_size or info.st_mode & 0o077):
        raise PermissionError()


class Session:
    def __init__(self, request, connected):
        self.connected = connected
        self.action = request.get("action")
        if self.action not in ("index", "run", "status"):
            raise Refused("invalid_request")
        self.codex = request.get("provider") == "codex"
        self.codex_issue = self.codex_home = None
        remote = CODEX_FIELDS if self.codex else REMOTE_FIELDS
        allowed = LOCAL_FIELDS | remote if self.action == "run" else LOCAL_FIELDS
        if request.keys() - allowed:
            raise Refused("invalid_request")
        self.support = root(request["support"])
        self.archive = root(request["archive"])
        if self.codex:
            import codex_session

            try:
                self.codex_home = codex_session.leased_home(self.support, self.archive)
            except codex_session.Unavailable as exc:
                raise Refused(exc.code) from exc
        self.database = self.support / "PersonOS.sqlite3"
        self.source = self.archive / "kristal.db"
        self.folder = self.support / "TiMem/sessions"
        self.legacy = self.support / "Runtime/session-memory/current"
        if self.legacy.exists() or self.legacy.is_symlink():
            raise Refused("legacy")
        if not connected():
            raise Refused("revoked")
        if not self.database.exists():
            raise Refused("waiting")
        with closing(readonly(self.database)) as db:
            settings = self.settings = registry(db)
        generation = settings.get("session_memory_generation", "")
        if (request.get("generation") or "") != generation:
            raise Refused("revoked")
        self.route = settings.get("session_memory_route") or None
        if self.route:
            checked_route(self.route)
            if not generation:
                raise Refused("revoked")
        self.model = self.route.split("/")[0] if self.route else None
        self.agents = settings.get("agents") != "off"
        # Pausing all external analysis only pauses new requests. Keep the
        # already approved local projection until its grant is withdrawn.
        approved = bool(self.route and self.agents and settings.get("session_memory_l2") == "on")
        self.l2 = approved and settings.get("chat") != "off"
        self.history = self.l2 and settings.get("session_memory_history") == "on"
        self.l3 = approved and settings.get("session_memory_l3") == "on"
        self.endpoint = self.credential = None
        self.scope = {}
        if self.l2:
            UUID(generation)
            self.since = float(settings["session_memory_since"])
            if not math.isfinite(self.since) or self.since <= 0:
                raise Refused("revoked")
        if self.action == "run":
            self.bind(request)
        if self.agents and not self.source.exists():
            raise Refused("waiting")
        if self.folder.parent.is_symlink() or self.folder.is_symlink() or self.source.is_symlink():
            raise PermissionError()

    def bind(self, request):
        if (not self.l2 or request.get("history") is not self.history or request.get("l3") is not self.l3):
            raise Refused("revoked")
        url = request["endpoint"]
        model_id = request["modelID"]
        if self.codex:
            import codex_session

            if url != codex_session.ENDPOINT or model_id != "personos-codex/" + request["model"]:
                raise Refused("route_changed")
        else:
            validate_endpoint(url)
            credential = request["apiKey"]
            if (not isinstance(credential, str) or not 1 <= len(credential) <= 4096 or not credential.isascii()
                    or any(not 33 <= ord(c) <= 126 for c in credential)):
                raise Refused("invalid_request")
            self.credential = credential
        if (self.route != request["model"] + "/" + hashlib.sha256(url.encode()).hexdigest()
                or not isinstance(model_id, str) or model_id != self.settings.get("session_memory_model_id")
                or not model_id.endswith("/" + self.model) or len(model_id) <= len(self.model) + 1):
            raise Refused("route_changed")
        self.endpoint = url

    def live(self):
        if not self.connected() or self.legacy.exists() or self.legacy.is_symlink():
            return False
        with closing(readonly(self.database)) as db:
            return registry(db) == self.settings

    def prepare(self):
        # Called after the session writer lock is acquired. A stale process
        # must not restore a display marker removed by a newer grant.
        if not self.live():
            raise Refused("revoked")
        marker(self.folder / "timeline.enabled", self.agents)
        marker(self.folder / "l3.enabled", self.l3)
        self.load_scope()

    def load_scope(self):
        if not self.l2 or self.history or maas.paused(self.support):
            return
        # A newly synchronized old conversation, including an append, does
        # not become a new session. Bind the decision to this exact version.
        def after_consent(value):
            try:
                date = datetime.fromisoformat(value)
                return date.tzinfo is not None and date.timestamp() > self.since
            except (ValueError, TypeError, OverflowError):
                return False

        with closing(readonly(self.source)) as db:
            db.create_function("after_consent", 1, after_consent, deterministic=True)
            # Original turns can arrive out of order. Only timestamps cross
            # this gate. The SDK still judges and releases the actual text.
            rows = db.execute("""
                select json_extract(metadata,'$.id'),item_id,version
                from kristal_items as i where account_domain='default' and user_id='local'
                and owner_app_id='personos' and subtype='agent.session' and kind='conversation'
                and visibility in ('app','domain') and after_consent(occurred_at)
                and json_extract(metadata,'$.channel')='agents'
                and not exists (
                    select 1 from json_each(i.payload,'$.messages') as m
                    where not after_consent(json_extract(m.value,'$.at'))
                )
            """)
            self.scope = {key: (item, version) for key, item, version in rows}

    def allows(self, stage):
        return self.l2 and (stage == "L2" or (stage == "L3" and self.l3))

    def permitted(self, key, stage, item, version):
        return self.allows(stage) and (self.history or self.scope.get(key) == (item, version))

    def current(self, stage):
        return bool((self.credential or self.codex_home) and not self.codex_issue
                    and self.allows(stage) and self.live())

    def authorized(self, db, support, model, key, stage):
        # Run inside the same transaction that records this attempt.
        return (self.support == support and model == self.model and (self.credential or self.codex_home)
                and not self.codex_issue
                and self.allows(stage) and (self.history or key in self.scope)
                and self.connected() and registry(db) == self.settings)


def summary(result, session):
    """Do not forward the CLI's source inventory, model metadata or arbitrary error text."""
    reply = dict(state=result["state"], external_enabled=session.l2, model_bound=bool(session.route),
                 model_available=bool(result.get("model_available")))
    if result.get("paused"):
        reply["paused"] = True
    for field in COUNTS:
        if field in result:
            reply[field] = int(result[field])
    for field in STAGES:
        if field in result:
            reply[field] = {k: int(v) for k, v in result[field].items() if k in OUTCOMES}
    issue = result.get("issue") or (result.get("last_service_issue") or {}).get("kind")
    if session.codex_issue:
        reply["issue"] = session.codex_issue
    elif (session.credential or session.codex) and isinstance(issue, str) and (
        issue in ("transport", "provider", "invalid_response", "model_mismatch", "missing_model")
        or re.fullmatch(r"[1-5][0-9]{2}", issue)
    ):
        reply["issue"] = issue
    return reply


def execute(request, *, connected):
    try:
        if not isinstance(request, dict):
            raise Refused("invalid_request")
        if request.get("action") == "codex_probe":
            import codex_session

            if request.keys() != {"action", "support", "archive"}:
                raise Refused("invalid_request")
            try:
                home = codex_session.leased_home(root(request["support"]), root(request["archive"]))
                model = codex_session.run(home, connected, maas.SYSTEM)
                return dict(state="ready", model=model)
            except codex_session.Unavailable as exc:
                return dict(state="unavailable", issue=exc.code)
        session = Session(request, connected)
        os.environ["PERSONOS_SESSION_SUPPORT"] = str(session.support)
        os.environ["PERSONOS_SESSION_ARCHIVE"] = str(session.archive)
        import worker

        if (worker.SUPPORT, worker.ARCHIVE) != (session.support, session.archive):
            raise Refused("invalid_request")
        with maas.managed(session):
            if session.action == "status":
                session.load_scope()
            try:
                result = worker.main(session.action)
            except worker.Changed:
                result = dict(state="refreshing")
            except maas.Unavailable:
                result = dict(state="failed", issue="provider")
            if not session.live():
                raise Refused("revoked")
            return summary(result, session)
    except Refused as exc:
        issue = exc.args[0]
        if issue == "waiting":
            return dict(state="waiting")
        return dict(state="failed", issue=issue)
    except (KeyError, TypeError, ValueError):
        return dict(state="failed", issue="invalid_request")
    except sqlite3.Error as exc:
        if getattr(exc, "sqlite_errorcode", 0) & 0xff in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
            return dict(state="busy")
        return dict(state="failed", issue="unavailable")


def connected():
    # The sole command has already been read. EOF or further input revokes this job.
    return not select.select([sys.stdin], [], [], 0)[0]


def main():
    os.umask(0o077)
    try:
        raw = sys.stdin.buffer.readline(MAX_REQUEST + 1)
        if len(raw) > MAX_REQUEST or not raw.endswith(b"\n"):
            return dict(state="failed", issue="invalid_request")
        return execute(json.loads(raw), connected=connected)
    except (ValueError, UnicodeError):
        return dict(state="failed", issue="invalid_request")
    except Exception:
        # The provider and the SDK may include private inputs in exception text.
        return dict(state="failed", issue="unavailable")


if __name__ == "__main__":
    print(json.dumps(main(), separators=(",", ":")), flush=True)
