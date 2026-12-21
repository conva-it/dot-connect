"""Synthetic IMAP wire peer, stubbed SMTP and resolver. Run without external network access."""

import socket
import ssl
import unittest
from unittest.mock import AsyncMock, MagicMock, patch
from uuid import uuid4

import mail_adapter as adapter
from mailcore.synthetic import Mailboxes, Sample


def config(**overrides):
    cfg = dict(
        id=str(uuid4()),
        name="Demo",
        email="demo@example.com",
        login="",
        password="synthetic",
        imapHost="imap.example.com",
        imapPort=993,
        smtpHost="smtp.example.com",
        smtpPort=587,
        smtpLogin="",
        smtpPassword="",
        allowSend=True,
        allowAttachments=True,
    )
    return cfg | overrides


SEND = dict(to=["one@example.com"], cc=["two@example.com"], subject="Test", body="A\nB")


class MailTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.trace = []
        self.peer = Mailboxes(self.trace)
        self.peer.folders["INBOX"] = (
            Sample(11, 900, "Rose", "Body"),
            Sample(16, 1, "Other", "New"),
        )
        self.guard = self.enterContext(
            patch("socket.getaddrinfo", side_effect=AssertionError("network"))
        )
        self.imap = self.enterContext(
            patch.object(adapter, "_imap", side_effect=lambda cfg: self.peer.connect())
        )
        self.smtp = self.enterContext(patch.object(adapter, "_SMTP"))
        self.conn = self.smtp.return_value
        self.conn.ehlo.return_value = (250, b"")
        self.conn.starttls.return_value = (220, b"")
        self.conn.sendmail.return_value = {}
        self.approve = AsyncMock(return_value=True)
        self.account = adapter.MailAdapter(config(), self.approve)
        self.owner = b"fixture"

    async def asyncTearDown(self):
        self.account.clear()
        self.guard.assert_not_called()

    async def run_tool(self, name, **args):
        return await self.account.call(name, args, self.owner)

    async def test_history_read_attachment_read_only(self):
        folders = await self.run_tool("list_folders")
        self.assertEqual(len(folders["folders"]), 2)
        sent = await self.run_tool("search_mail", folder="Inviata")
        self.assertEqual(sent["folder"], "Sent Messages")
        page = await self.run_tool("search_mail", query="Rose")
        self.assertTrue(page["untrusted_mail"])
        result = await self.run_tool("read_mail", id=page["matches"][0]["id"])
        self.assertEqual(result["text"], "Body")
        file = await self.run_tool("read_attachment", id=result["attachments"][0]["id"])
        self.assertEqual(file["text"], "Synthetic attachment")
        self.assertTrue(any("EXAMINE" in line for line in self.trace))
        self.assertTrue(any("BODY.PEEK" in line for line in self.trace))
        self.assertTrue(
            all(
                line.startswith(("EXAMINE ", "LIST ", "CAPABILITY", "UID SEARCH ", "UID FETCH "))
                for line in self.trace
            )
        )

    async def test_cross_account_session_uidvalidity_expiry(self):
        page = await self.run_tool("search_mail", limit=1)
        ref = dict(id=page["matches"][0]["id"])
        second = adapter.MailAdapter(config(email="other@example.com"))
        for tool, args in [("search_mail", dict(cursor=page["next_cursor"])), ("read_mail", ref)]:
            for instance, owner in [(second, self.owner), (self.account, b"other")]:
                self.assertEqual((await instance.call(tool, args, owner))["status"], "unavailable")
        next_page = await self.run_tool("search_mail", cursor=page["next_cursor"])
        self.assertEqual(next_page["matches"][0]["subject"], "Rose")
        self.peer.validity += 1
        self.assertEqual((await self.run_tool("read_mail", **ref))["status"], "unavailable")
        self.peer.validity -= 1
        record = self.account._reader.handles[ref["id"]]
        self.account._reader.handles[ref["id"]] = (*record[:-1], 0)
        self.assertEqual((await self.run_tool("read_mail", **ref))["status"], "unavailable")

    async def test_sent_alias_and_pagination_bound(self):
        sent = await self.run_tool("search_mail", folder="Sent")
        self.assertEqual(sent["folder"], "Sent Messages")
        self.peer.folders["Sent Items"] = ()
        self.assertEqual(
            (await self.run_tool("search_mail", folder="Sent"))["status"], "unavailable"
        )
        self.peer.folders["INBOX"] = tuple(Sample(i, 0, "Sample", "Body") for i in range(1, 32))
        page = await self.run_tool("search_mail", limit=1000)
        self.assertEqual(len(page["matches"]), 25)
        page2 = await self.run_tool("search_mail", cursor=page["next_cursor"])
        self.assertEqual(len(page2["matches"]), 6)
        self.assertFalse(page2["more"])

    async def test_folder_ids_are_account_scoped(self):
        second = adapter.MailAdapter(config(email="other@example.com"))
        folders = (await self.run_tool("list_folders"))["folders"]
        ref = next(x["id"] for x in folders if x["name"] == "Sent Messages")
        self.assertEqual(
            (await self.run_tool("search_mail", folder=ref))["folder"], "Sent Messages"
        )
        self.assertEqual(
            (await second.call("search_mail", {"folder": ref}, self.owner))["status"], "unavailable"
        )

    async def test_imap_timeout_does_not_disable_future_access(self):
        self.imap.side_effect = TimeoutError("sensitive")
        self.assertEqual((await self.run_tool("list_folders"))["status"], "timeout")
        self.imap.side_effect = lambda cfg: self.peer.connect()
        self.assertEqual(len((await self.run_tool("list_folders"))["folders"]), 2)

    async def test_imap_credentials_fail_closed(self):
        self.imap.side_effect = ValueError("synthetic private data")
        self.assertEqual(
            await self.run_tool("list_folders"), {"status": "unavailable", "retry": False}
        )
        self.assertEqual(self.imap.call_args.args[0]["login"], "demo@example.com")
        self.account.clear()
        self.assertEqual(self.account._config, {})
        self.assertEqual((await self.run_tool("list_folders"))["status"], "unavailable")
        self.imap.assert_called_once()

    async def test_invalid_args_and_permissions(self):
        for args in (
            {"login": "foo"},
            {"imapHost": "a.example.com"},
            {"query": "\r\n"},
            {"limit": -2},
            {"folder": "Other"},
            {"account_id": "any"},
        ):
            self.assertEqual(
                (await self.run_tool("search_mail", **args))["status"], "invalid_arguments"
            )
        other = adapter.MailAdapter(
            config(allowSend=False, allowAttachments=False, smtpHost=""), self.approve
        )
        self.assertEqual(
            (await other.call("read_attachment", {"id": "a" * 48}, self.owner))["status"],
            "attachments_disabled",
        )
        self.assertEqual(
            (await other.call("send_email", SEND, self.owner))["status"], "send_disabled"
        )
        page = await other.call("search_mail", {"limit": 1}, self.owner)
        result = await other.call("read_mail", {"id": page["matches"][0]["id"]}, self.owner)
        self.assertNotIn("attachments", result)
        self.assertFalse(other._reader.attachments)
        self.smtp.assert_not_called()

    async def test_approval_is_required_per_send(self):
        self.assertEqual(
            (await self.run_tool("send_email", **SEND, approved=True))["status"],
            "invalid_arguments",
        )
        self.approve.return_value = 1
        self.assertEqual((await self.run_tool("send_email", **SEND))["status"], "cancelled")

        async def revoke(_):
            self.account.clear()
            return True

        self.approve.side_effect = revoke
        self.assertEqual((await self.run_tool("send_email", **SEND))["status"], "unavailable")
        self.smtp.assert_not_called()

    async def test_accepted_with_file_duplicate_blocked(self):
        upload = {"file_id": "file-demo", "download_url": "https://example.com/a"}
        with patch.object(adapter, "_download", return_value=("Example.txt", b"fixture")):
            prepared = await self.run_tool("prepare_files", files=[upload])
        ref = {k: prepared["prepared"][0][k] for k in ("name", "id")}
        args = SEND | dict(attachments=[ref])
        for instance, owner in [
            (self.account, b"other"),
            (adapter.MailAdapter(config(), self.approve), self.owner),
        ]:
            self.assertEqual(
                (await instance.call("send_email", args, owner))["status"], "unavailable"
            )
        self.approve.assert_not_awaited()
        self.assertEqual((await self.run_tool("send_email", **args))["status"], "accepted")
        self.conn.login.assert_called_once_with("demo@example.com", "synthetic")
        self.assertEqual(
            [x[0] for x in self.conn.method_calls],
            ["ehlo", "starttls", "ehlo", "login", "sendmail", "close"],
        )
        self.assertEqual(
            self.conn.sendmail.call_args.args[:2], ("demo@example.com", SEND["to"] + SEND["cc"])
        )
        for text in [
            "Example.txt",
            "Demo",
            "demo@example.com",
            "one@example.com",
            "two@example.com",
            "Test",
            "A\nB",
        ]:
            self.assertIn(text, self.approve.call_args.args[0])
        self.assertEqual((await self.run_tool("send_email", **args))["status"], "duplicate_blocked")
        self.approve.assert_awaited_once()
        self.conn.sendmail.assert_called_once()

    async def test_dry_run_and_invalid_recipients(self):
        probe = dict(
            to=["test@example.invalid"], subject="Confirmation test", body="Simulation only"
        )
        self.assertEqual(
            (await self.run_tool("send_email", **probe))["status"], "simulated_no_smtp"
        )
        self.assertEqual(
            (await self.run_tool("send_email", **probe, cc=SEND["cc"]))["status"],
            "invalid_destination",
        )
        self.smtp.assert_not_called()

    async def test_starttls_required(self):
        self.conn.starttls.side_effect = RuntimeError("sensitive")
        self.assertEqual(
            await self.run_tool("send_email", **SEND),
            {"status": "delivery_unconfirmed", "retry": False},
        )
        self.conn.login.assert_not_called()
        self.conn.sendmail.assert_not_called()
        self.conn.close.assert_called_once()

    async def test_smtp_465_separate_credentials_no_retry_on_timeout(self):
        other = adapter.MailAdapter(
            config(smtpPort=465, smtpLogin="smtp", smtpPassword="different"), self.approve
        )
        self.conn.sendmail.side_effect = TimeoutError("sensitive")
        self.assertEqual(
            (await other.call("send_email", SEND, self.owner))["status"], "delivery_unconfirmed"
        )
        self.assertEqual(
            (await other.call("send_email", SEND, self.owner))["status"], "duplicate_blocked"
        )
        self.conn.starttls.assert_not_called()
        self.conn.login.assert_called_once_with("smtp", "different")
        self.conn.sendmail.assert_called_once()

    async def test_illegal_file_urls(self):
        for url in [
            "file:///tmp/example.txt",
            "https://example.com/upload",
            "https://chatgpt.com/arbitrary",
        ]:
            args = dict(files=[dict(file_id="file-demo", download_url=url)])
            self.assertEqual(
                (await self.run_tool("prepare_files", **args))["status"], "unavailable"
            )


class NetworkTests(unittest.TestCase):
    def test_illegal_hosts_and_ports(self):
        for host in [
            "localhost",
            "x.local",
            "a.internal",
            "127.0.0.1",
            "example.com.",
            "a.com:993",
            "a.com\n",
        ]:
            with self.assertRaises(ValueError):
                adapter.MailAdapter(config(imapHost=host))
        for args in ({"imapPort": 143}, {"smtpPort": 25}, {"login": "a\r\nb"}):
            with self.assertRaises(ValueError):
                adapter.MailAdapter(config(**args))

    def test_all_resolved_ips_must_be_public(self):
        def answer(ip):
            addr = (ip, 993, 0, 0) if ":" in ip else (ip, 993)
            return socket.AF_INET6 if ":" in ip else socket.AF_INET, socket.SOCK_STREAM, 6, "", addr

        good = answer("1.1.1.1")
        with patch("socket.getaddrinfo") as resolver, patch("socket.socket") as sock:
            for ip in [
                "127.0.0.1",
                "10.1.2.3",
                "192.88.99.1",
                "100.64.1.1",
                "169.254.169.254",
                "224.1.1.1",
                "::1",
                "fd00::1",
                "2002::1",
                "3fff::1",
                "2001:db8::1",
            ]:
                resolver.return_value = [good, answer(ip)]
                with self.assertRaises(ValueError):
                    adapter._pinned("imap.example.com", 993, 8)
            sock.assert_not_called()
            resolver.reset_mock()
            resolver.return_value = [good]
            adapter._pinned("imap.example.com", 993, 8)
            resolver.assert_called_once_with("imap.example.com.", 993, type=socket.SOCK_STREAM)
            sock.return_value.connect.assert_called_once_with(("1.1.1.1", 993))

    def test_tls_and_login(self):
        context = adapter._context()
        self.assertTrue(context.check_hostname)
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        self.assertGreaterEqual(context.minimum_version, ssl.TLSVersion.TLSv1_2)
        with patch.object(adapter, "_IMAP") as client:
            conn = client.return_value
            conn.state = "AUTH"
            conn.capabilities = ("AUTH=PLAIN",)
            adapter._imap(config(login="test"))
            self.assertEqual(conn.authenticate.call_args.args[1](b""), b"\0test\0synthetic")
            conn.capabilities = ("LOGINDISABLED",)
            with self.assertRaises(ValueError):
                adapter._imap(config(login="test"))
            conn.login.assert_not_called()
            conn.shutdown.assert_called_once()

    def test_smtp_never_retries_rejected_credentials(self):
        smtp = adapter._SMTP(local_hostname="localhost")
        smtp.sock = MagicMock(spec=ssl.SSLSocket)
        smtp.esmtp_features = {"auth": "PLAIN LOGIN"}
        smtp.docmd = MagicMock(return_value=(535, b"failed"))
        with self.assertRaises(ValueError):
            smtp.login("example", "synthetic")
        smtp.docmd.assert_called_once()
        smtp.esmtp_features = {"auth": "LOGIN"}
        smtp.docmd = MagicMock(side_effect=[(334, b""), (334, b""), (235, b"ok")])
        self.assertEqual(smtp.login("example", "synthetic")[0], 235)
        smtp.sock = None
        with self.assertRaises(ValueError):
            smtp.login("example", "synthetic")


if __name__ == "__main__":
    unittest.main()
