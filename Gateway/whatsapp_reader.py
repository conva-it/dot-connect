"""Private, read-only view over the linked device archive. No WhatsApp client calls."""

import hashlib
import hmac
import json
import secrets
import sqlite3
import time
from pathlib import Path
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from pydantic import BaseModel, ConfigDict, Field


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)


class WAQuery(Strict):
    query: str = Field(default="", max_length=180)
    cursor: str = Field(default="", pattern=r"^(?:[0-9a-f]{48})?$")
    limit: int = Field(default=20, ge=1, le=30)
    chat_id: str = Field(default="", pattern=r"^(?:[0-9a-f]{32})?$")


class WARead(Strict):
    id: str = Field(pattern=r"^[a-f0-9]{64}$")


def safe(text, n):
    if not isinstance(text, str):
        raise ValueError()
    return "".join(c for c in text[:n] if c.isprintable() or c == "\n")


class Archive:
    def __init__(self, path, key, owner):
        if len(key) != 32:
            raise ValueError()
        self.path = Path(path)
        self.cipher = AESGCM(key)
        self.owner = owner
        self.salt = secrets.token_bytes(32)
        self.pages = {}

    def clear(self):
        self.cipher = None
        self.pages.clear()
        self.owner = None

    def decode(self, row):
        msgid, ts, data = row
        if not isinstance(data, bytes) or len(data) > 1048576:
            raise ValueError()
        aad = f"dot-wa-v1:{msgid}:{ts}".encode()
        raw = json.loads(self.cipher.decrypt(data[:12], data[12:], aad))
        chat = hmac.new(self.salt, raw["chat_id"].encode(), hashlib.sha256).hexdigest()[:32]
        return dict(
            id=msgid,
            timestamp=ts,
            chat_id=chat,
            chat=safe(raw.get("chat_name") or raw["chat_id"], 160),
            author=safe(raw.get("author", ""), 160),
            from_me=raw.get("from_me") is True,
            group=raw.get("is_group") is True,
            text=safe(raw.get("text", ""), 32000),
        )

    def call(self, action, request, owner):
        if not self.owner or not hmac.compare_digest(self.owner, owner):
            raise PermissionError()
        if self.path.is_symlink() or self.path.parent.is_symlink() or not self.path.is_file():
            return {"status": "archive_unavailable"}
        db = sqlite3.connect(self.path.as_uri() + "?mode=ro", uri=True, timeout=2)
        try:
            db.execute("PRAGMA query_only=ON")
            db.execute("PRAGMA trusted_schema=OFF")
            db.setlimit(sqlite3.SQLITE_LIMIT_LENGTH, 1100000)
            since = int(time.time()) - 90 * 86400
            if action == "read_whatsapp":
                row = db.execute(
                    "SELECT id,ts,payload FROM messages WHERE id=? AND ts>=?", (request.id, since)
                ).fetchone()
                if not row:
                    return {"status": "unavailable"}
                return {"untrusted": True, **self.decode(row)}
            now = time.monotonic()
            self.pages = {k: v for k, v in self.pages.items() if v[-1] > now}
            if request.cursor:
                kind, req, upper, last, seen, _ = self.pages[request.cursor]
                if kind != action:
                    raise ValueError()
                seen = set(seen)
            else:
                req, upper, last, seen = request, 2**62, "", set()
            matches = []
            needle = req.query.strip().casefold()
            rows = db.execute(
                "SELECT id,ts,payload FROM messages WHERE ts>=? AND (ts,id)<(?,?) ORDER BY ts DESC,id DESC LIMIT 501",
                (since, upper, last),
            )
            more = False
            for index, row in enumerate(rows):
                if len(matches) == req.limit or index >= 500:
                    more = True
                    break
                last, upper, _ = row
                item = self.decode(row)
                chat = item["chat_id"]
                if req.chat_id and chat != req.chat_id:
                    continue
                if action == "list_whatsapp_chats":
                    if chat in seen or needle not in item["chat"].casefold():
                        continue
                    seen.add(chat)
                    matches.append({k: item[k] for k in ("chat_id", "chat", "group", "timestamp")})
                elif needle in " ".join(item[k] for k in ("chat", "author", "text")).casefold():
                    item["text"] = item["text"][:350]
                    matches.append(item)
            out = {"matches": matches, "untrusted": True, "more": more}
            if more:
                while len(self.pages) >= 24:
                    self.pages.pop(next(iter(self.pages)))
                out["next_cursor"] = secrets.token_hex(24)
                self.pages[out["next_cursor"]] = (action, req, upper, last, seen, now + 600)
            return out
        finally:
            db.close()
