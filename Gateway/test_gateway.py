import os
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import httpx
import local
from catalog import TOOLS, identity
from transport import serve_socket
from whatsapp_reader import WAQuery

META = {"openai/subject": "synthetic", "openai/session": "sample"}


class Contract(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(dir="/private/tmp")))
        self.hub = local.fixture(self.root, identity(META))
        self.addCleanup(self.hub.close)
        self.network = self.enterContext(
            patch("socket.getaddrinfo", side_effect=AssertionError("network"))
        )

    def tearDown(self):
        self.network.assert_not_called()

    async def test_native_check(self):
        out = await local.run({"mode": "check"})
        self.assertEqual(out["sources"], 3)
        self.assertEqual(set(out["tools"]), set(TOOLS))
        self.assertEqual(out["lines"], [])

    async def test_boundary(self):
        path = self.root / "test.sock"
        async with (
            serve_socket(path, "local-only", self.hub),
            httpx.AsyncClient(
                transport=httpx.AsyncHTTPTransport(uds=str(path), trust_env=False), trust_env=False
            ) as client,
        ):
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertEqual((await client.post(local.URL, json={})).status_code, 401)
            client.headers["X-Internal-Auth"] = "local-only"
            for headers in ({"Origin": "null"}, {"Host": "remote.example.com"}):
                self.assertEqual(
                    (await client.post(local.URL, json={}, headers=headers)).status_code, 403
                )
            self.assertEqual((await client.post(local.URL, content=b"X" * 66000)).status_code, 413)
            self.assertEqual(
                (await client.post(local.URL, json={"method": "other"})).status_code, 400
            )

    async def test_reject_ambiguous_frames(self):
        path = self.root / "test.sock"
        async with (
            serve_socket(path, "local-only", self.hub),
            httpx.AsyncClient(
                transport=httpx.AsyncHTTPTransport(uds=str(path), trust_env=False),
                trust_env=False,
                headers={"X-Internal-Auth": "local-only", "Content-Type": "application/json"},
            ) as client,
        ):
            for bad in (
                b'{"jsonrpc":"2.0","id":1,"method":"ping","method":"tools/list"}',
                b'{"jsonrpc":"2.0","method":"tools/call","params":{"name":"list_accounts","arguments":{}}}',
                b'{"jsonrpc":"2.0","id":1,"method":"ping","result":"private"}',
                b'{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_accounts","arguments":{},"_meta":{"openai/subject":"private","openai/subject":"other"}}}',
            ):
                response = await client.post(local.URL, content=bad)
                self.assertEqual(response.status_code, 400)
                self.assertEqual(response.content, b"")
                self.assertEqual(response.headers["cache-control"], "no-store")

    async def test_sessions_and_scopes(self):
        async with local.session(self.hub, self.root) as sdk:
            catalog = {t.name: t for t in (await sdk.list_tools()).tools}
            self.assertEqual(len(catalog), 11)
            self.assertEqual(
                [k for k, t in catalog.items() if not t.annotations.readOnlyHint], ["send_email"]
            )
            self.assertEqual(catalog["prepare_files"].meta, {"openai/fileParams": ["files"]})
            self.assertFalse(any("send" in k and "whatsapp" in k for k in catalog))
            for meta in (
                {},
                dict(META, **{"openai/subject": "other"}),
                dict(META, **{"openai/session": "other"}),
            ):
                res = await sdk.call_tool("list_accounts", {}, meta=meta)
                self.assertTrue(res.isError)

            async def call(tool, **args):
                return await sdk.call_tool(tool, args, meta=META)

            a, b, wa = (await call("list_accounts")).structuredContent["accounts"]
            self.assertFalse(wa["send"])
            account = a["account_id"]
            found = (await call("search_mail", account_id=account)).structuredContent
            ref = found["matches"][0]["id"]
            wrong = await call("read_mail", account_id=b["account_id"], id=ref)
            self.assertEqual(wrong.structuredContent["status"], "unavailable")
            for tool, args in [
                ("search_mail", dict(account_id=account, host="do-not-echo")),
                ("read_mail", dict(account_id="whatsapp", id=ref)),
                (
                    "send_email",
                    dict(
                        account_id=account,
                        to=["test@example.com"],
                        subject="Test",
                        body="do-not-echo",
                    ),
                ),
                ("read_attachment", dict(account_id=account, id="f" * 48)),
                ("search_whatsapp", dict(account_id=account)),
                ("search_mail", {}),
            ]:
                error = await call(tool, **args)
                self.assertTrue(error.isError)
                self.assertNotIn("do-not-echo", str(error))
        self.assertFalse(self.hub.accounts)
        with self.assertRaises(PermissionError):
            await self.hub.call("list_accounts", {}, META)

    async def test_authenticated_archive(self):
        archive = self.hub.archive
        with self.assertRaises(PermissionError):
            archive.call("search_whatsapp", WAQuery(), b"other")
        async with local.session(self.hub, self.root) as sdk:

            async def chats():
                return await sdk.call_tool(
                    "list_whatsapp_chats", dict(account_id="whatsapp"), meta=META
                )

            self.assertEqual((await chats()).structuredContent["matches"][0]["chat"], "Studio")
            db = sqlite3.connect(archive.path)
            db.execute("UPDATE messages SET ts=ts-1")
            db.commit()
            db.close()
            result = await chats()
            self.assertTrue(result.isError)
            self.assertNotIn("Prism", str(result))

    async def test_native_search_limited_to_selected_source(self):
        from test_mail_adapter import config
        from mailcore.synthetic import Mailboxes, Sample

        peer = Mailboxes([])
        peer.folders["INBOX"] = (Sample(1, 1, "Prism", "private body"),)
        account = config(enabled=True, allowSend=True)
        req = dict(mode="mail", account=account, password=account.pop("password"), query="Prism")
        with (
            patch("mail_adapter._imap", side_effect=lambda cfg: peer.connect()),
            patch("mail_adapter._SMTP") as smtp,
        ):
            response = await local.run(req)
            self.assertEqual(response["lines"], ["Prism"])
            self.assertNotIn("private body", str(response))
            self.assertEqual(response["sources"], 1)
            account["enabled"] = False
            with self.assertRaises(PermissionError):
                await local.run(req)
            smtp.assert_not_called()

    async def test_native_whatsapp_query(self):
        import base64
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        from unittest.mock import patch
        import json, time

        path = self.root / "Library/Application Support/DotConnectOSS/WhatsApp"
        path.mkdir(parents=True)
        key = os.urandom(32)
        ts = int(time.time())
        nonce = os.urandom(12)
        raw = json.dumps(dict(chat_id="test", chat_name="Studio", text="Prism")).encode()
        mid = "c" * 64
        payload = nonce + AESGCM(key).encrypt(nonce, raw, f"dot-wa-v1:{mid}:{ts}".encode())
        db = sqlite3.connect(path / "messages.db")
        db.execute("CREATE TABLE messages(id TEXT PRIMARY KEY, ts INTEGER, payload BLOB)")
        db.execute("INSERT INTO messages VALUES(?,?,?)", (mid, ts, payload))
        db.commit()
        db.close()
        with patch.object(Path, "home", return_value=self.root):
            response = await local.run(
                dict(mode="whatsapp", key=base64.b64encode(key).decode(), query="Prism")
            )
            self.assertEqual(response["lines"], ["Studio · Prism"])
