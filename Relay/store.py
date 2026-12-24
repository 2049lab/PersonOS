"""Transactional mailboxes. The relay never receives pairing keys, queries, choices or excerpts."""
from __future__ import annotations

import hashlib
import hmac
import os
import secrets
import sqlite3
import time
from contextlib import closing
from pathlib import Path
from typing import Any

from fastapi import HTTPException


def digest(value: str) -> str:
    return hashlib.sha256(value.encode("ascii")).hexdigest()


class Store:
    def __init__(self, directory: Path) -> None:
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.path = directory / "relay.sqlite3"
        with closing(self.open()) as db:
            os.chmod(self.path, 0o600)
            db.executescript("""
                PRAGMA journal_mode=WAL;
                CREATE TABLE IF NOT EXISTS invitation(code TEXT PRIMARY KEY, expires INTEGER);
                CREATE TABLE IF NOT EXISTS channel(
                    id TEXT PRIMARY KEY, mac TEXT NOT NULL, phone TEXT NOT NULL, token TEXT,
                    epoch TEXT, seen INTEGER NOT NULL DEFAULT 0, touched INTEGER NOT NULL);
                CREATE TABLE IF NOT EXISTS message(
                    channel TEXT REFERENCES channel(id) ON DELETE CASCADE, id TEXT, epoch TEXT,
                    expires INTEGER, request TEXT, reply TEXT, PRIMARY KEY(channel,id));
                CREATE INDEX IF NOT EXISTS inbox ON message(channel,epoch,expires);
                CREATE INDEX IF NOT EXISTS expired ON message(expires);
                CREATE TABLE IF NOT EXISTS notification(
                    channel TEXT REFERENCES channel(id) ON DELETE CASCADE, ticket TEXT,
                    expires INTEGER, PRIMARY KEY(channel,ticket));
            """)

    def open(self) -> sqlite3.Connection:
        db = sqlite3.connect(self.path, timeout=2, isolation_level=None)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA foreign_keys=ON")
        return db

    def clean(self) -> None:
        now = int(time.time())
        with closing(self.open()) as db:
            db.execute("DELETE FROM invitation WHERE expires<=?", (now,))
            db.execute("DELETE FROM message WHERE expires<=?", (now,))
            db.execute("DELETE FROM notification WHERE expires<=?", (now,))
            db.execute("DELETE FROM channel WHERE touched<? AND NOT EXISTS (SELECT 1 FROM message WHERE message.channel=channel.id)", (now - 30 * 86400,))

    def invite(self) -> str:
        code = secrets.token_urlsafe(32)
        with closing(self.open()) as db:
            db.execute("INSERT INTO invitation VALUES (?,?)", (digest(code), int(time.time()) + 600))
        return code

    def enroll(self, channel: str, code: str, mac: str, phone: str) -> None:
        with closing(self.open()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            if not db.execute("DELETE FROM invitation WHERE code=? AND expires>?", (digest(code), time.time())).rowcount:
                raise HTTPException(403)
            if mac == phone or not db.execute(
                "INSERT OR IGNORE INTO channel(id,mac,phone,touched) VALUES(?,?,?,?)",
                (channel, mac, phone, int(time.time())),
            ).rowcount:
                raise HTTPException(409)

    def authorize(self, channel: str, token: str, role: str) -> sqlite3.Row:
        with closing(self.open()) as db:
            row = db.execute("SELECT * FROM channel WHERE id=?", (channel,)).fetchone()
        if row is None or not hmac.compare_digest(row[role], digest(token)):
            raise HTTPException(403)
        return row

    def revoke(self, channel: str) -> None:
        with closing(self.open()) as db:
            db.execute("DELETE FROM channel WHERE id=?", (channel,))

    def register(self, channel: str, token: str | None) -> None:
        with closing(self.open()) as db:
            if not db.execute("UPDATE channel SET token=? WHERE id=? AND phone!=''", (token, channel)).rowcount:
                raise HTTPException(403)

    def push(self, channel: str, ticket: str, expires: int) -> str | None:
        with closing(self.open()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            row = db.execute("SELECT token FROM channel WHERE id=?", (channel,)).fetchone()
            if not row or not row["token"]:
                return None
            if db.execute("SELECT count(*) FROM notification WHERE channel=? AND expires>?",
                          (channel, time.time())).fetchone()[0] >= 32:
                raise HTTPException(429)
            if not db.execute("INSERT OR IGNORE INTO notification VALUES(?,?,?)", (channel, ticket, expires)).rowcount:
                raise HTTPException(409)
            return row["token"]

    def unregister(self, channel: str, token: str) -> None:
        with closing(self.open()) as db:
            db.execute("UPDATE channel SET token=NULL WHERE id=? AND token=?", (channel, token))

    def heartbeat(self, channel: str, epoch: str, start: bool) -> None:
        now = int(time.time())
        with closing(self.open()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            if start:
                db.execute("DELETE FROM message WHERE channel=? AND epoch!=?", (channel, epoch))
                db.execute("UPDATE channel SET epoch=? WHERE id=? AND mac!=''", (epoch, channel))
            if not db.execute("UPDATE channel SET seen=?,touched=? WHERE id=? AND epoch=?",
                              (now, now, channel, epoch)).rowcount:
                raise HTTPException(409)

    def pause(self, channel: str, epoch: str) -> None:
        with closing(self.open()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            if db.execute("UPDATE channel SET epoch=NULL,seen=0 WHERE id=? AND epoch=?", (channel, epoch)).rowcount:
                db.execute("DELETE FROM message WHERE channel=? AND epoch=?", (channel, epoch))

    def submit(self, channel: str, epoch: str, mid: str, box: str) -> None:
        now = int(time.time())
        with closing(self.open()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            if not db.execute("SELECT 1 FROM channel WHERE id=? AND epoch=? AND seen>?",
                              (channel, epoch, now - 24)).fetchone():
                raise HTTPException(409)
            if db.execute("SELECT count(*) FROM message WHERE channel=? AND expires>?",
                          (channel, now)).fetchone()[0] >= 8:
                raise HTTPException(429)
            if not db.execute("INSERT OR IGNORE INTO message VALUES(?,?,?,?,?,NULL)",
                              (channel, mid, epoch, now + 21, box)).rowcount:
                raise HTTPException(409)

    def take(self, channel: str, epoch: str) -> dict[str, Any] | None:
        with closing(self.open()) as db, db:
            row = db.execute("""SELECT id, request FROM message WHERE channel=? AND epoch=?
                AND request IS NOT NULL AND expires>? ORDER BY expires,rowid LIMIT 1""",
                             (channel, epoch, time.time())).fetchone()
            if row and db.execute("""UPDATE message SET request=NULL WHERE channel=? AND epoch=? AND id=?
                    AND request IS NOT NULL""", (channel, epoch, row["id"])).rowcount:
                return {"id": row["id"], "epoch": epoch, "box": row["request"]}
        return None

    def answer(self, channel: str, epoch: str, mid: str, box: str, finish: bool = False) -> None:
        with closing(self.open()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            if not db.execute("""UPDATE message SET reply=? WHERE channel=? AND epoch=? AND id=?
                    AND request IS NULL AND reply IS NULL AND expires>?""",
                              (box, channel, epoch, mid, time.time())).rowcount:
                raise HTTPException(410)

            if finish:
                # Only the original waiting HTTP call can collect this last encrypted reply.
                db.execute("""UPDATE channel SET mac='',phone='',token=NULL,epoch=NULL,seen=0,touched=0
                           WHERE id=? AND epoch=?""", (channel, epoch))
                db.execute("DELETE FROM message WHERE channel=? AND id!=?", (channel, mid))
                db.execute("DELETE FROM notification WHERE channel=?", (channel,))

    def result(self, channel: str, epoch: str, mid: str) -> str | None:
        with closing(self.open()) as db:
            row = db.execute("SELECT reply FROM message WHERE channel=? AND epoch=? AND id=? AND expires>?",
                             (channel, epoch, mid, time.time())).fetchone()
            if row is None:
                raise HTTPException(410)
            return row["reply"]

    def drop(self, channel: str, epoch: str, mid: str) -> None:
        with closing(self.open()) as db, db:
            db.execute("BEGIN IMMEDIATE")
            db.execute("DELETE FROM message WHERE channel=? AND epoch=? AND id=?", (channel, epoch, mid))
            db.execute("""DELETE FROM channel WHERE id=? AND touched=0 AND NOT EXISTS
                       (SELECT 1 FROM message WHERE channel=?)""", (channel, channel))


def directory() -> Path:
    return Path(os.environ.get("PERSONOS_RELAY_DIR", "./.personos-relay"))


if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description="Issue a one-time PersonOS relay invitation valid for ten minutes")
    parser.add_argument("command", choices=["invite"])
    parser.parse_args()
    print(Store(directory()).invite())
