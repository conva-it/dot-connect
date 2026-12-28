"""Remote catalog exercised over an isolated local MCP socket. No real native bridge."""

import asyncio
import base64
import secrets
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import local
import remote
from catalog import identity

META = {"openai/subject": "dummy", "openai/session": "one", "openai/organization": "synthetic"}
OTHER = META | {"openai/session": "two"}
CATALOG = {
    "dot_status",
    "dot_connect",
    "list_accounts",
    "list_whatsapp_chats",
    "list_folders",
    "search_mail",
    "read_mail",
    "read_attachment",
    "prepare_files",
    "prepare_email",
    "send_email",
    "send_email_direct",
    "send_whatsapp_direct",
    "search_whatsapp",
    "read_whatsapp",
    "prepare_whatsapp",
    "send_whatsapp",
}


class StartupTests(unittest.IsolatedAsyncioTestCase):
    async def test_first_access_follows_ready_event_without_replay(self):
        bridge = remote.Bridge()
        events = []

        def capture(**event):
            events.append(event.get("state", event["op"]))
            if "tag" in event:
                bridge.pending[event["tag"]].set_result({"ok": True})

        bridge.emit = capture
        for state in ("starting", "offline"):
            bridge.tunnel_state(state)
            task = asyncio.create_task(bridge.rpc("access"))
            await asyncio.sleep(0.01)
            self.assertFalse(task.done())
            bridge.tunnel_state("ready")
            self.assertEqual(await task, {"ok": True})
        self.assertEqual(events, ["starting", "ready", "access", "offline", "ready", "access"])
        self.assertFalse(bridge.pending)


class NativeFixture:
    """Stand-in for native permission checks and a one-use, peer-bound draft."""

    def __init__(self, key):
        self.key = key
        self.owner = identity(META).hex()
        self.paired = self.writes = self.tested = False
        self.online = True
        self.direct = False
        self.events = []
        self.pending = None
        self.accepted = 0

    async def __call__(self, op, peer, **params):
        self.events.append(op)
        if op == "connect":
            return {"code": "123456"}
        if not self.paired or peer != self.owner:
            return {"paired": False}
        if op == "access":
            reply = dict(paired=True, online=self.online, writes=self.writes, tested=self.tested, direct=self.direct)
            if params["read"] and self.online:
                reply["key"] = base64.b64encode(self.key).decode()
            return reply
        if op == "simulation":
            self.tested = True
            return {"ok": True}
        if op == "mail_list":
            return {"accounts": []}
        if not self.writes or not self.online:
            raise PermissionError()
        if op == "prepare":
            if params["handle"] != "a" * 64:
                raise PermissionError()
            preview = dict(name="Demo", phone="+12025550144", text=params["text"], draft="d" * 32)
            self.pending = peer, preview
            return preview
        if op == "confirm" or (op == "confirm_direct" and self.direct and self.tested):
            if self.pending != (peer, params):
                return {"result": "unavailable"}
            self.pending = None
            self.accepted += 1
            return {"result": "sent"}
        raise PermissionError()


class RemoteContract(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(dir="/private/tmp")))
        key = secrets.token_bytes(32)
        random_bytes = secrets.token_bytes
        with patch.object(
            local.secrets, "token_bytes", side_effect=lambda n: key if n == 32 else random_bytes(n)
        ):
            local.fixture(self.root, identity(META)).close()
        self.native = NativeFixture(key)
        self.remote = remote.Remote(self.native, self.root / "sample.db")
        self.addCleanup(self.remote.close)
        self.dns = self.enterContext(
            patch("socket.getaddrinfo", side_effect=AssertionError("network"))
        )

    def tearDown(self):
        self.dns.assert_not_called()

    async def test_direct_whatsapp_separate_opt_in_and_revocation(self):
        self.native.paired = self.native.writes = self.native.tested = True
        ref = (await self.remote.call("search_whatsapp", {}, META))["matches"][0]["id"]

        async def preview():
            return await self.remote.call("prepare_whatsapp", dict(id=ref, text="Synthetic"), META)

        async def submit(args):
            return await self.remote.call("send_whatsapp_direct", {k: args[k] for k in remote.TEST}, META)

        draft = await preview()
        self.assertFalse(draft["direct"])
        self.assertEqual(await submit(draft), remote.reject())
        self.native.direct = True
        self.assertEqual(await submit(remote.TEST), remote.reject())
        draft = await preview()
        self.assertTrue(draft["direct"])
        self.native.direct = False
        self.assertEqual(await submit(draft), remote.reject())
        self.native.direct = True
        draft = await preview()
        self.assertEqual(await submit(draft | {"text": "Altered"}), remote.reject())
        self.assertEqual((await submit(await preview()))["status"], "sent")
        self.assertEqual(self.native.accepted, 1)

    async def test_mcp_catalog_and_pairing(self):
        async with local.session(self.remote, self.root) as sdk:

            async def catalog():
                tools = {t.name: t for t in (await sdk.list_tools()).tools}
                self.assertEqual(set(tools), CATALOG)
                self.assertEqual(
                    {name for name, tool in tools.items() if not tool.annotations.readOnlyHint},
                    {"dot_connect", "send_whatsapp", "send_email", "send_email_direct", "send_whatsapp_direct"},
                )
                for key in ("send_email_direct", "send_whatsapp_direct"):
                    self.assertTrue(tools[key].annotations.destructiveHint)
                    self.assertTrue(tools[key].annotations.openWorldHint)
                    self.assertFalse(tools[key].annotations.readOnlyHint)
                self.assertTrue(tools["send_email"].annotations.destructiveHint)
                self.assertTrue(tools["send_email"].annotations.openWorldHint)
                self.assertEqual(tools["prepare_files"].meta, {"openai/fileParams": ["files"]})
                for name in remote.MAIL:
                    self.assertIn("account_id", tools[name].inputSchema["required"])
                self.assertTrue(tools["send_whatsapp"].annotations.destructiveHint)
                self.assertTrue(tools["send_whatsapp"].annotations.openWorldHint)
                return {k: v.model_dump() for k, v in tools.items()}

            async def call(tool, meta=META, **args):
                result = await sdk.call_tool(tool, args, meta=meta)
                self.assertFalse(result.isError)
                return result.structuredContent

            before = await catalog()
            self.assertFalse((await call("dot_status", {}))["conversation_identified"])
            self.assertFalse((await call("dot_status"))["paired"])
            self.assertEqual((await call("dot_connect"))["status"], "pending")
            for tool, args in [
                ("search_whatsapp", {}),
                ("list_accounts", {}),
                ("send_whatsapp", remote.TEST),
            ]:
                self.assertTrue((await sdk.call_tool(tool, args, meta=META)).isError)
            self.native.paired = True
            self.assertTrue((await call("dot_status"))["paired"])
            self.assertEqual(
                (await call("list_accounts"))["accounts"],
                [dict(channel="whatsapp", read=True, send=False, direct=False, groups="read_only")],
            )
            self.assertEqual(
                (await call("send_whatsapp", **remote.TEST))["status"], "simulated_no_send"
            )
            self.assertTrue((await call("dot_status"))["test_received"])
            self.assertNotIn("confirm", self.native.events)
            self.native.writes = True
            self.assertEqual(before, await catalog())
            result = await call("search_whatsapp", query="Prism")
            self.assertTrue(result["untrusted"])
            ref = result["matches"][0]["id"]
            self.assertEqual((await call("read_whatsapp", id=ref))["text"], "Prism 42")
            for field in META:
                wrong = META | {field: "different"}
                self.assertFalse((await call("dot_status", wrong))["paired"])
                denied = await sdk.call_tool("read_whatsapp", {"id": ref}, meta=wrong)
                self.assertTrue(denied.isError)
                self.assertNotIn("Prism", str(denied))
            preview = await call("prepare_whatsapp", id=ref, text="Synthetic message")
            self.assertEqual(preview["status"], "preview")
            self.assertTrue(preview["untrusted"])
            fields = {k: preview[k] for k in remote.TEST}
            self.assertTrue((await sdk.call_tool("send_whatsapp", fields, meta=OTHER)).isError)
            self.assertNotIn("confirm", self.native.events)
            self.assertEqual((await call("send_whatsapp", **fields))["status"], "sent")
            self.assertEqual((await call("send_whatsapp", **fields))["status"], "unavailable")
            self.assertEqual(self.native.accepted, 1)
        self.assertFalse(self.remote.recent)

    async def test_preview_requires_recent_individual_result_and_write_permission(self):
        self.native.paired = True
        args = dict(id="a" * 64, text="Synthetic")

        async def prepare():
            return (await self.remote.call("prepare_whatsapp", args, META))["status"]

        self.assertEqual(await prepare(), "unavailable")
        await self.remote.call("read_whatsapp", {"id": args["id"]}, META)
        self.assertEqual(await prepare(), "unavailable")
        self.native.writes = True
        self.remote.recent[args["id"]] = (identity(OTHER), float("inf"))
        self.assertEqual(await prepare(), "unavailable")
        self.remote.recent[args["id"]] = (identity(META), 0)
        self.assertEqual(await prepare(), "unavailable")
        self.assertNotIn("prepare", self.native.events)

    async def test_tampered_drafts_and_reserved_simulation(self):
        self.native.paired = self.native.writes = True

        async def send(fields):
            return (await self.remote.call("send_whatsapp", fields, META))["status"]

        for field in ["text", "name", "phone"]:
            self.assertEqual(
                await send(remote.TEST | {field: remote.TEST[field] + "1"}), "unavailable"
            )
        self.assertEqual(await send(remote.TEST | {"draft": "1" * 32}), "unavailable")
        self.assertNotIn("simulation", self.native.events)
        self.assertNotIn("confirm", self.native.events)
        ref = (await self.remote.call("search_whatsapp", {}, META))["matches"][0]["id"]
        preview = await self.remote.call("prepare_whatsapp", {"id": ref, "text": "Test"}, META)
        original = {k: preview[k] for k in remote.TEST}
        for field, altered in dict(
            name="Other", phone="+12025550155", text="Changed", draft="b" * 32
        ).items():
            self.assertEqual(await send(original | {field: altered}), "unavailable")
        with self.assertRaises(ValueError):
            await send(original | {"approved": True})
        self.native.writes = False
        self.assertEqual(await send(original), "unavailable")
        self.assertEqual(self.native.accepted, 0)

    async def test_offline_and_revoked_during_search(self):
        self.native.paired = self.native.writes = True
        self.native.online = False
        for action, args in [
            ("search_whatsapp", {}),
            ("send_whatsapp", remote.TEST | {"draft": "1" * 32, "phone": "+12025550144"}),
        ]:
            self.assertEqual((await self.remote.call(action, args, META))["status"], "unavailable")
        self.assertNotIn("confirm", self.native.events)
        self.native.online = True

        async def revoke(op, **params):
            if op == "access" and not params["read"]:
                self.native.paired = False
            return await self.native(op, **params)

        self.remote.rpc = revoke
        result = await self.remote.call("search_whatsapp", {}, META)
        self.assertEqual(result, {"status": "unavailable", "retry": False})
        self.assertIsNone(self.remote.archive)
        self.assertFalse(self.remote.recent)

    async def test_corrupted_encrypted_archive(self):
        self.native.paired = True
        db = sqlite3.connect(self.remote.path)
        try:
            db.execute("UPDATE messages SET ts=ts-1")
            db.commit()
        finally:
            db.close()
        async with local.session(self.remote, self.root) as sdk:
            result = await sdk.call_tool("search_whatsapp", {}, meta=META)
            self.assertTrue(result.isError)
            self.assertNotIn("Prism", str(result))
            self.assertNotIn(base64.b64encode(self.native.key).decode(), str(result))
        self.assertFalse(self.remote.recent)


if __name__ == "__main__":
    unittest.main()
