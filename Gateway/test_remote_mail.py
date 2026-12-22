"""Remote mail contract on an isolated Unix socket with two synthetic IMAP peers."""

from pathlib import Path
import tempfile
import unittest
import secrets
from unittest.mock import patch
from uuid import uuid4

import local
import mail_adapter
import remote
from mailcore.synthetic import Mailboxes, Sample
from test_mail_adapter import config
from test_remote import META, OTHER, NativeFixture


PROBE = dict(
    to=["test@example.invalid"],
    cc=["copy@example.invalid"],
    subject="Confirmation test",
    body="Simulation only",
)
MESSAGE = dict(to=["one@example.com"], cc=["two@example.com"], subject="Test", body="A\nB")


class NativeMail(NativeFixture):
    def __init__(self):
        super().__init__(b"x" * 32)
        self.paired = True
        self.online = False  # Disconnected WhatsApp must not prevent mail operations.
        self.tested_mail = []
        self.grants = {}
        self.configs = {}
        for label in ["Studio", "Home"]:
            uid = str(uuid4()).upper()
            self.configs[uid] = config(
                id=uid,
                name=label,
                email=f"{label}@example.com",
                password="private_fixture",
                sendVerified=False,
            )
            self.grants[uid] = dict(
                account_id=uid,
                name=label,
                send=False,
                attachments=True,
                revision=str(uuid4()),
                allowSend=True,
            )

    def revise(self, uid, **changes):
        self.grants[uid].update(revision=str(uuid4()), **changes)
        grant = self.grants[uid]
        self.configs[uid].update(
            sendVerified=grant["send"],
            allowSend=grant["allowSend"],
            allowAttachments=grant["attachments"],
        )

    async def __call__(self, op, peer, **params):
        if not op.startswith("mail_"):
            return await super().__call__(op, peer, **params)
        self.events.append(op)
        if not self.paired or peer != self.owner:
            return {}
        if op == "mail_list":
            return {"accounts": list(self.grants.values())}
        uid = params["account_id"]
        if uid not in self.grants or params["revision"] != self.grants[uid]["revision"]:
            return {}
        if op == "mail_config":
            return {"config": self.configs[uid].copy()}
        if op == "mail_simulated":
            self.tested_mail.append(uid)
            self.revise(uid)
            return {"ok": True}
        raise AssertionError("Unexpected RPC")


class RemoteMailTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(dir="/private/tmp")))
        self.native = NativeMail()
        self.a, self.b = self.native.grants
        self.remote = remote.Remote(self.native)
        self.addCleanup(self.remote.close)
        self.network = self.enterContext(
            patch("socket.getaddrinfo", side_effect=AssertionError("network"))
        )
        self.trace = []
        self.peers = {}
        for uid, cfg in self.native.configs.items():
            box = self.peers[uid] = Mailboxes(self.trace)
            box.folders["INBOX"] = (
                Sample(11, 900, "Rose", cfg["name"]),
                Sample(16, 1, "Other", "New"),
            )
        self.imap = self.enterContext(
            patch.object(
                mail_adapter, "_imap", side_effect=lambda cfg: self.peers[cfg["id"]].connect()
            )
        )
        self.smtp = self.enterContext(patch.object(mail_adapter, "_SMTP"))
        self.conn = self.smtp.return_value
        self.conn.ehlo.return_value = (250, b"")
        self.conn.starttls.return_value = (220, b"")
        self.conn.sendmail.return_value = {}

    def tearDown(self):
        self.network.assert_not_called()

    async def run_mail(self, action, account=None, **args):
        return await self.remote.call(action, {"account_id": account or self.a, **args}, META)

    async def test_sdk_mail_and_attachment_with_wa_offline(self):
        async with local.session(self.remote, self.root) as sdk:

            async def tool(action, account, **args):
                result = await sdk.call_tool(action, {"account_id": account, **args}, meta=META)
                self.assertFalse(result.isError)
                return result.structuredContent

            listing = await sdk.call_tool("list_accounts", {}, meta=META)
            self.assertNotIn("revision", str(listing))
            self.assertNotIn("private_fixture", str(listing))
            wa, a, b = listing.structuredContent["accounts"]
            self.assertFalse(wa["read"])
            self.assertEqual([a["name"], b["name"]], ["Studio", "Home"])
            self.assertFalse(a["send"])
            self.assertTrue(a["simulation"])
            self.assertEqual(len((await tool("list_folders", self.a))["folders"]), 2)
            page = await tool("search_mail", self.a, limit=1)
            cursor = page["next_cursor"]
            self.assertEqual(
                (await tool("search_mail", self.b, cursor=cursor))["status"], "unavailable"
            )
            page = await tool("search_mail", self.a, cursor=cursor)
            ref = page["matches"][0]["id"]
            self.assertEqual((await tool("read_mail", self.b, id=ref))["status"], "unavailable")
            mail = await tool("read_mail", self.a, id=ref)
            self.assertEqual(mail["text"], "Studio")
            file_id = mail["attachments"][0]["id"]
            self.assertEqual(
                (await tool("read_attachment", self.b, id=file_id))["status"], "unavailable"
            )
            file = await tool("read_attachment", self.a, id=file_id)
            self.assertEqual(file["text"], "Synthetic attachment")
            attachment = {k: file["prepared"][0][k] for k in ("name", "id")}
            bad = await sdk.call_tool(
                "prepare_email",
                dict(account_id=self.b, attachments=[attachment], **PROBE),
                meta=META,
            )
            self.assertTrue(bad.isError)
            draft = await tool("prepare_email", self.a, attachments=[attachment], **PROBE)
            self.assertEqual(draft["payload"]["account_name"], "Studio")
            self.assertEqual(draft["payload"]["sender"], "Studio@example.com")
            self.assertTrue(draft["simulation"])
            result = await sdk.call_tool("send_email", draft["payload"], meta=META)
            self.assertEqual(result.structuredContent["status"], "simulated_no_smtp")
            self.assertEqual(result.structuredContent["cc_count"], 1)
            self.assertEqual(result.structuredContent["file_count"], 1)
            self.assertEqual(self.native.tested_mail, [self.a])
            self.assertFalse(
                (await sdk.call_tool("list_accounts", {}, meta=META)).structuredContent["accounts"][
                    1
                ]["send"]
            )
            self.assertTrue(any("EXAMINE" in x for x in self.trace))
            self.assertTrue(any("BODY.PEEK" in x for x in self.trace))
            self.assertTrue(
                all(
                    x.startswith(("EXAMINE ", "LIST ", "CAPABILITY", "UID SEARCH ", "UID FETCH "))
                    for x in self.trace
                )
            )
        self.assertFalse(self.remote.mail)
        self.smtp.assert_not_called()

    async def test_interleaved_whatsapp_and_email_with_chat_upload(self):
        random_bytes = secrets.token_bytes
        with patch.object(
            local.secrets,
            "token_bytes",
            side_effect=lambda n: self.native.key if n == 32 else random_bytes(n),
        ):
            local.fixture(self.root, remote.identity(META)).close()
        self.native.online = True
        self.remote.path = self.root / "sample.db"
        async with local.session(self.remote, self.root) as sdk:

            async def tool(action, **args):
                result = await sdk.call_tool(action, args, meta=META)
                self.assertFalse(result.isError)
                return result.structuredContent

            page = await tool("search_mail", account_id=self.a, query="Rose")
            upload = {"file_id": "file-demo", "download_url": "https://example.com/a"}
            with patch.object(mail_adapter, "_download", return_value=("Example.txt", b"fixture")):
                prepared = await tool("prepare_files", account_id=self.a, files=[upload])
            ref = {k: prepared["prepared"][0][k] for k in ("name", "id")}
            chat = await tool("search_whatsapp", query="Prism")
            mail = await tool("read_mail", account_id=self.a, id=page["matches"][0]["id"])
            self.assertEqual(mail["text"], "Studio")
            draft = await tool("prepare_email", account_id=self.a, **PROBE, attachments=[ref])
            message = await tool("read_whatsapp", id=chat["matches"][0]["id"])
            self.assertEqual(message["text"], "Prism 42")
            simulation = await tool("send_email", **draft["payload"])
            self.assertEqual(simulation["status"], "simulated_no_smtp")
            self.assertEqual(simulation["file_count"], 1)
            self.smtp.assert_not_called()

    async def test_reject_foreign_caller_credential_injection_or_config_mismatch(self):
        async with local.session(self.remote, self.root) as sdk:
            account = {"account_id": self.a}
            for data, peer in [
                ({}, META),
                (account, OTHER),
                (account | {"login": "x"}, META),
                (account | {"imapHost": "x"}, META),
                ({"account_id": str(uuid4())}, META),
            ]:
                result = await sdk.call_tool("search_mail", data, meta=peer)
                self.assertTrue(result.isError)
                self.assertNotIn("private_fixture", str(result))
            self.assertNotIn("mail_config", self.native.events)
            self.native.configs[self.a] = self.native.configs[self.b]
            self.assertEqual(await self.run_mail("list_folders"), remote.reject())
            self.imap.assert_not_called()

    async def test_changed_account_under_same_grant_discards_handles_and_drafts(self):
        for field in ("login", "imapHost", "smtpHost", "smtpLogin", "email"):
            page = await self.run_mail("search_mail", limit=1)
            handle = page["matches"][0]["id"]
            draft = (await self.run_mail("prepare_email", **PROBE))["payload"]
            settings = self.native.configs[self.a]
            original = settings[field]
            settings[field] = "new.example.com" if field.endswith("Host") else "new@example.com"
            before = self.imap.call_count
            self.assertEqual(await self.run_mail("read_mail", id=handle), remote.reject())
            self.assertEqual(self.imap.call_count, before)
            settings[field] = original
            self.assertEqual(await self.run_mail("send_email", **draft), remote.reject())
            self.assertEqual((await self.run_mail("read_mail", id=handle))["status"], "unavailable")
        self.smtp.assert_not_called()

    async def test_read_revocation_clears_state(self):
        def revoke(config):
            self.native.revise(self.a, attachments=False)
            return self.peers[self.a].connect()

        self.imap.side_effect = revoke
        result = await self.run_mail("search_mail")
        self.assertEqual(result, remote.reject())
        self.assertNotIn(self.a, self.remote.mail)
        self.assertEqual(await self.run_mail("read_attachment", id="b" * 48), remote.reject())

    async def test_direct_send_scoped_one_shot(self):
        self.native.revise(self.a, send=True)

        async def draft():
            return await self.run_mail("prepare_email", **MESSAGE)

        async def submit(preview):
            return await self.run_mail("send_email_direct", **preview["payload"])

        original = await draft()
        self.assertFalse(original["direct"])
        self.assertEqual(await submit(original), remote.reject())
        self.native.revise(self.a, send=True, direct=True)
        self.assertEqual(await submit(await draft()), remote.reject())
        self.native.configs[self.a]["directAllowed"] = True
        self.assertEqual(await submit(original), remote.reject())
        sample = await self.run_mail("prepare_email", **PROBE)
        self.assertFalse(sample["direct"])
        self.assertEqual(await submit(sample), remote.reject())
        active = await draft()
        self.assertTrue(active["direct"])
        self.assertEqual(await self.run_mail("send_email_direct", **(active["payload"] | {"account_id": self.b})), remote.reject())
        self.native.revise(self.a, direct=False)
        self.assertEqual(await submit(active), remote.reject())
        self.smtp.assert_not_called()
        self.native.revise(self.a, direct=True)
        current = await draft()
        self.assertEqual((await submit(current))["status"], "accepted")
        self.assertEqual(await submit(current), remote.reject())
        self.conn.sendmail.assert_called_once()

    async def test_sdk_direct_revocation_during_auth(self):
        self.native.revise(self.a, send=True, direct=True)
        self.native.configs[self.a]["directAllowed"] = True
        self.conn.login.side_effect = lambda *_: self.native.revise(self.a, direct=False)
        async with local.session(self.remote, self.root) as sdk:
            accounts = (await sdk.call_tool("list_accounts", {}, meta=META)).structuredContent["accounts"]
            self.assertEqual([x["direct"] for x in accounts], [False, True, False])
            result = await sdk.call_tool("prepare_email", {"account_id": self.a, **MESSAGE}, meta=META)
            self.assertTrue(result.structuredContent["direct"])
            done = await sdk.call_tool("send_email_direct", result.structuredContent["payload"], meta=META)
            self.assertEqual(done.structuredContent, remote.reject())
        self.conn.login.assert_called_once()
        self.conn.sendmail.assert_not_called()

    async def test_send_requires_matching_current_grants(self):
        self.assertEqual(await self.run_mail("prepare_email", **MESSAGE), remote.reject())
        self.native.revise(self.a, send=True)
        self.native.configs[self.a]["sendVerified"] = False
        self.assertEqual(await self.run_mail("prepare_email", **MESSAGE), remote.reject())
        self.native.revise(self.a, allowSend=False)
        self.assertEqual(await self.run_mail("prepare_email", **PROBE), remote.reject())
        self.native.revise(self.a, allowSend=True)
        draft = (await self.run_mail("prepare_email", **MESSAGE))["payload"]
        self.assertFalse(self.remote.mail[self.a].adapter._config)
        self.assertFalse(self.remote.mail[self.a].adapter._reader.config)
        self.native.revise(self.a, send=True)
        self.assertEqual(await self.run_mail("send_email", **draft), remote.reject())
        self.smtp.assert_not_called()

    async def test_exact_payload_and_one_shot(self):
        self.native.revise(self.a, send=True)
        self.native.revise(self.b, send=True)
        for key, altered in dict(
            account_id=self.b,
            sender="other@example.com",
            account_name="Other",
            draft="0" * 48,
            subject="Changed",
            body="changed",
            to=["other@example.com"],
            cc=[],
            attachments=[dict(id="f" * 48, name="Other.txt")],
        ).items():
            draft = (await self.run_mail("prepare_email", **MESSAGE))["payload"]
            self.assertEqual(
                await self.run_mail("send_email", **(draft | {key: altered})), remote.reject()
            )
        draft = (await self.run_mail("prepare_email", **MESSAGE))["payload"]
        session = self.remote.mail[self.a]
        session.pending = (session.pending[0], 0)
        self.assertEqual(await self.run_mail("send_email", **draft), remote.reject())
        self.smtp.assert_not_called()
        draft = (await self.run_mail("prepare_email", **MESSAGE))["payload"]
        with self.assertRaises(PermissionError):
            await self.remote.call("send_email", draft, OTHER)
        self.assertEqual((await self.run_mail("send_email", **draft))["status"], "accepted")
        self.assertEqual(await self.run_mail("send_email", **draft), remote.reject())
        fresh = (await self.run_mail("prepare_email", **MESSAGE))["payload"]
        self.assertEqual(
            (await self.run_mail("send_email", **fresh))["status"], "duplicate_blocked"
        )
        self.conn.sendmail.assert_called_once()
        self.assertEqual(
            self.conn.sendmail.call_args.args[:2],
            ("Studio@example.com", MESSAGE["to"] + MESSAGE["cc"]),
        )

    async def test_revocation_during_smtp_authentication(self):
        self.native.revise(self.a, send=True)
        draft = (await self.run_mail("prepare_email", **MESSAGE))["payload"]
        self.conn.login.side_effect = lambda *_: self.native.revise(self.a, send=False)
        self.assertEqual(await self.run_mail("send_email", **draft), remote.reject())
        self.conn.login.assert_called_once()
        self.conn.sendmail.assert_not_called()
        self.conn.close.assert_called_once()
