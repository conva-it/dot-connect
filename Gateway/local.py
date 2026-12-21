"""One private MCP round trip. Only the native app can select the reader and its source."""

import asyncio
import base64
from contextlib import asynccontextmanager
import json
import logging
import os
from pathlib import Path
import secrets
import sqlite3
import sys
import tempfile
import time
from uuid import uuid4

import httpx
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from mailcore.synthetic import Mailboxes, Sample
from catalog import Hub, TOOLS, identity
from mail_adapter import MailAdapter
from transport import serve_socket
from settings import archive_path
from whatsapp_reader import Archive

URL = "http://localhost/mcp"


@asynccontextmanager
async def session(hub, root):
    path = root / "stream.sock"
    guard = secrets.token_urlsafe(32)
    try:
        async with (
            serve_socket(path, guard, hub),
            httpx.AsyncClient(
                transport=httpx.AsyncHTTPTransport(uds=str(path), trust_env=False),
                trust_env=False,
                headers={"X-Internal-Auth": guard},
            ) as client,
            streamable_http_client(URL, http_client=client) as (r, w, _),
            ClientSession(r, w) as sdk,
        ):
            await sdk.initialize()
            yield sdk
    finally:
        hub.close()


def fixture(root, owner):
    key = secrets.token_bytes(32)
    path = root / "sample.db"
    msgid = "a" * 64
    ts = int(time.time())
    nonce = secrets.token_bytes(12)
    sample = dict(
        chat_id="studio",
        chat_name="Studio",
        author="Demo",
        text="Prism 42",
        is_group=False,
        from_me=False,
    )
    data = nonce + AESGCM(key).encrypt(
        nonce, json.dumps(sample).encode(), f"dot-wa-v1:{msgid}:{ts}".encode()
    )
    db = sqlite3.connect(path)
    try:
        db.execute("CREATE TABLE messages(id TEXT PRIMARY KEY, ts INTEGER, payload BLOB)")
        db.execute("INSERT INTO messages VALUES(?,?,?)", (msgid, ts, data))
        db.commit()
    finally:
        db.close()

    def adapter(cfg, approve):
        peer = Mailboxes([])
        peer.folders["INBOX"] = (Sample(1, 1, "Prism", cfg["name"]),)
        backend = MailAdapter(cfg, None)
        backend._reader.connect = lambda *a, **kw: peer.connect()
        return backend

    accounts = [
        dict(
            id=str(uuid4()),
            name=name,
            email="test@example.com",
            imapHost="imap.example.com",
            imapPort=993,
            password="synthetic",
            allowAttachments=False,
            allowSend=False,
        )
        for name in ("Studio", "Home")
    ]
    return Hub(owner, accounts, Archive(path, key, owner), None, adapter)


async def run(payload):
    meta = {"openai/subject": "dot-local", "openai/session": secrets.token_hex(32)}
    owner = identity(meta)
    with tempfile.TemporaryDirectory(prefix="dc-", dir="/private/tmp") as tmp:
        root = Path(tmp)
        if payload == {"mode": "check"}:
            hub = fixture(root, owner)
        elif payload["mode"] == "mail":
            cfg = payload["account"]
            if cfg["enabled"] is not True:
                raise PermissionError()
            hub = Hub(
                owner,
                [dict(cfg, allowSend=False, allowAttachments=False, password=payload["password"])],
                None,
                None,
            )
        elif payload["mode"] == "whatsapp":
            path = archive_path()
            hub = Hub(
                owner,
                [],
                Archive(path, base64.b64decode(payload["key"], validate=True), owner),
                None,
            )
        else:
            raise ValueError()
        async with session(hub, root) as sdk:

            async def call(tool, **args):
                out = await sdk.call_tool(tool, args, meta=meta)
                if out.isError or not out.structuredContent:
                    raise ValueError()
                return out.structuredContent

            tools = sorted(t.name for t in (await sdk.list_tools()).tools)
            if tools != sorted(TOOLS):
                raise ValueError()
            status = await call("system_status")
            accounts = (await call("list_accounts"))["accounts"]
            if status["accounts"] != len(accounts) or any(a["send"] for a in accounts):
                raise ValueError()
            if payload["mode"] == "check":
                if len(accounts) != 3:
                    raise ValueError()
                for a in accounts[:2]:
                    args = dict(account_id=a["account_id"])
                    page = await call("search_mail", query="Prism", **args)
                    item = await call("read_mail", id=page["matches"][0]["id"], **args)
                    if item["text"] != a["name"]:
                        raise ValueError()
                page = await call("search_whatsapp", account_id="whatsapp", query="prism")
                item = await call(
                    "read_whatsapp", account_id="whatsapp", id=page["matches"][0]["id"]
                )
                if item["text"] != "Prism 42":
                    raise ValueError()
                return {"tools": tools, "sources": len(accounts), "lines": [], "more": False}
            q = payload["query"].strip()
            if not q or len(accounts) != 1:
                raise ValueError()
            mail = payload["mode"] == "mail"
            page = await call(
                "search_mail" if mail else "search_whatsapp",
                account_id=accounts[0]["account_id"],
                query=q,
                limit=10,
            )
            lines = [
                m["subject"] if mail else m["chat"] + " · " + m["text"] for m in page["matches"]
            ]
            return {"tools": tools, "sources": 1, "lines": lines, "more": page["more"]}


if __name__ == "__main__":
    os.umask(0o077)
    logging.disable(logging.CRITICAL)
    try:
        if sys.argv[1:] == ["--remote"]:
            from remote import Bridge

            asyncio.run(Bridge().run())
            sys.exit(0)
        data = json.loads(sys.stdin.buffer.read(65536))
        print(json.dumps(asyncio.run(run(data))))
    except Exception:
        sys.exit(1)
