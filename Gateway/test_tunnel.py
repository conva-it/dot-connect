"""No credential lookup, operating system child, live socket or network."""

import asyncio
from contextlib import asynccontextmanager
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import AsyncMock, MagicMock, patch

import tunnel


ID = "tunnel_" + "a" * 32
KEY = "sk-" + "mock_" * 9
METRIC = "commands_poll_last_successful_timestamp_seconds"


class Child:
    def __init__(self):
        self.returncode = None
        self.terminate = MagicMock(side_effect=self.exit)
        self.kill = MagicMock(side_effect=self.exit)
        self.wait = AsyncMock(side_effect=self.stopped)
        self.done = asyncio.Event()

    def exit(self):
        self.returncode = 1
        self.done.set()

    async def stopped(self):
        await self.done.wait()
        return self.returncode


class SupervisorTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(dir="/private/tmp")))
        self.binary = self.root / "test-client"
        self.binary.write_bytes(b"fixture")
        self.binary.chmod(0o700)
        self.enterContext(patch.object(tunnel, "_CLIENT", self.binary))
        self.enterContext(patch.object(tunnel, "_DIGEST", hashlib.sha256(b"fixture").hexdigest()))
        self.enterContext(patch.object(tunnel, "_INTERVAL", 0.005))
        self.enterContext(patch.object(tunnel, "_BACKOFF", 0.005))
        self.enterContext(patch.object(tunnel, "_MAX_BACKOFF", 0.02))
        self.enterContext(patch.object(tunnel, "_TERMINATE_TIMEOUT", 0.04))
        self.enterContext(patch.object(Path, "is_socket", Path.is_file))
        self.dns = self.enterContext(
            patch("socket.getaddrinfo", side_effect=AssertionError("network"))
        )
        self.enterContext(patch.object(tunnel, "serve_socket", self.socket))
        self.launch = self.enterContext(
            patch("asyncio.create_subprocess_exec", side_effect=self.spawn)
        )
        self.health = self.enterContext(patch.object(tunnel, "_connected", return_value=True))
        self.children = []
        self.starts = []
        self.states = []
        self.notify = asyncio.Queue()
        self.service = object()
        self.guard = None
        self.folder = None

    def tearDown(self):
        self.dns.assert_not_called()
        if self.folder:
            self.assertFalse(self.folder.exists())
        for child in self.children:
            self.assertIsNotNone(child.returncode)
            self.assertTrue(child.wait.await_count)

    @asynccontextmanager
    async def socket(self, path, guard, service):
        self.assertIs(service, self.service)
        self.folder = path.parent
        self.guard = guard
        path.touch()
        try:
            yield
        finally:
            self.assertTrue(all(c.returncode is not None for c in self.children))
            self.guard = None
            path.unlink()

    async def spawn(self, *args, **kwargs):
        config = Path(args[args.index("--config") + 1])
        self.starts.append((args, kwargs["env"].copy(), config.read_text(), self.guard))
        child = Child()
        self.children.append(child)
        return child

    def emit(self, state):
        self.states.append(state)
        self.notify.put_nowait(state)

    async def expect(self, *states):
        for state in states:
            self.assertEqual(await asyncio.wait_for(self.notify.get(), 2), state)

    def running(self):
        return tunnel.running(ID, KEY, self.emit, self.service)

    async def test_private_launch_and_cleanup(self):
        async with self.running():
            await self.expect("starting", "ready")
            args, env, content, guard = self.starts[0]
            self.assertEqual(args[0], str(self.binary))
            self.assertEqual(args[args.index("--control-plane.initial-poll-timeout") + 1], "1s")
            self.assertNotIn("--control-plane.poll-timeout", args)
            self.assertTrue(guard)
            self.assertNotIn(KEY, str(args) + content)
            self.assertNotIn(guard, str(args) + content)
            self.assertEqual(env["MCP_RUNTIME_HEADER_VALUE"], guard)
            self.assertEqual(env["CONTROL_PLANE_API_KEY"], KEY)
            self.assertEqual(
                set(env),
                {
                    "MCP_RUNTIME_HEADER_VALUE",
                    "CONTROL_PLANE_API_KEY",
                    "PATH",
                    "HOME",
                    "TMPDIR",
                    "MCP_UNIX_SOCKET_PATH",
                },
            )
            self.assertTrue(Path(env["MCP_UNIX_SOCKET_PATH"]).is_socket())
            self.assertEqual(self.folder.stat().st_mode & 0o777, 0o700)
            self.assertEqual((self.folder / "profile.json").stat().st_mode & 0o777, 0o600)
            profile = json.loads(content)
            self.assertFalse(profile["admin_ui"]["enabled"])
            self.assertEqual(profile["control_plane"]["api_key"], "env:CONTROL_PLANE_API_KEY")
            self.assertEqual(
                profile["mcp"]["server_urls"],
                [
                    {
                        "channel": "main",
                        "url": "http://localhost/mcp",
                        "unix_socket": "env:MCP_UNIX_SOCKET_PATH",
                    }
                ],
            )
            self.assertEqual(
                profile["mcp"]["extra_headers"], {"X-Internal-Auth": "env:MCP_RUNTIME_HEADER_VALUE"}
            )
            self.assertEqual(
                profile["mcp"]["discovery_extra_headers"], profile["mcp"]["extra_headers"]
            )
            self.assertTrue(
                all(
                    self.launch.call_args.kwargs[x] == asyncio.subprocess.DEVNULL
                    for x in ("stdin", "stdout", "stderr")
                )
            )
            self.assertFalse(self.launch.call_args.kwargs["env"])
        self.children[0].terminate.assert_called_once()
        self.children[0].kill.assert_not_called()

    async def test_invalid_key_or_id_never_start(self):
        for identifier, key in [
            (ID[:-1], KEY),
            (ID, KEY + "\n"),
            (ID, "sk-admin-" + KEY),
            (ID, ""),
        ]:
            with self.assertRaises(ValueError) as raised:
                async with tunnel.running(identifier, key, self.emit, self.service):
                    self.fail("entered invalid context")
            self.assertNotIn(KEY, str(raised.exception))
        self.assertEqual(self.states, ["failed"] * 4)
        self.launch.assert_not_awaited()

    async def test_digest_and_permissions_before_launch(self):
        self.binary.chmod(0o722)
        with self.assertRaises(RuntimeError):
            tunnel._verify_client()
        self.binary.unlink()
        self.binary.symlink_to(self.root)
        with self.assertRaises(RuntimeError):
            tunnel._verify_client()
        self.binary.unlink()
        self.binary.write_bytes(b"modified")
        self.binary.chmod(0o700)
        async with self.running():
            await self.expect("starting", "failed")
        self.launch.assert_not_awaited()

    async def test_health_loss_recovery_and_crash(self):
        async with self.running():
            await self.expect("starting", "ready")
            self.health.return_value = False
            await self.expect("offline")
            self.health.return_value = True
            await self.expect("ready")
            self.children[0].exit()
            await self.expect("offline", "ready")
            self.assertNotEqual(self.starts[0][1]["HOME"], self.starts[1][1]["HOME"])
        self.assertEqual(len(self.starts), 2)

    async def test_stalled_start_restarts_without_overlapping_children(self):
        self.health.return_value = False
        with patch.object(tunnel, "_DEADLINE", 0):
            async with self.running():
                await self.expect("starting", "offline")
                self.health.return_value = True
                await self.expect("ready")
                self.assertIsNotNone(self.children[0].returncode)

    async def test_slow_initial_poll_reports_retry_without_restarting_healthy_client(self):
        self.health.return_value = False
        with patch.object(tunnel, "_START_GRACE", 0.01):
            async with self.running():
                await self.expect("starting", "offline")
                self.health.return_value = True
                await self.expect("ready")
                self.assertEqual(len(self.starts), 1)

    async def test_wake_recycles_only_the_stale_client(self):
        clock = MagicMock()
        clock.time.return_value = 1000
        with patch.object(tunnel, "time", clock):
            async with self.running():
                await self.expect("starting", "ready")
                clock.time.return_value += 7200
                await asyncio.sleep(0.035)
                self.assertEqual(len(self.starts), 1)
                self.assertEqual(self.states, ["starting", "ready"])
                self.health.return_value = False
                clock.time.return_value += 7200
                await self.expect("offline")
                self.health.return_value = True
                await self.expect("ready")
                self.assertEqual(len(self.starts), 2)
                self.assertIsNotNone(self.children[0].returncode)

    async def test_cancel_during_spawn_reaps_late_child(self):
        began, resume = asyncio.Event(), asyncio.Event()

        async def late(*args, **kwargs):
            began.set()
            await resume.wait()
            child = await self.spawn(*args, **kwargs)
            child.terminate.side_effect = None
            return child

        async def worker():
            async with self.running():
                await asyncio.Event().wait()

        self.launch.side_effect = late
        task = asyncio.create_task(worker())
        await asyncio.wait_for(began.wait(), 2)
        task.cancel()
        resume.set()
        with self.assertRaises(asyncio.CancelledError):
            await task
        self.children[0].terminate.assert_called_once()
        self.children[0].kill.assert_called_once()

    async def test_launch_errors_are_redacted_and_backoff_is_bounded(self):
        delays = []
        retried = asyncio.Event()
        self.launch.side_effect = OSError(KEY)

        async def wait(stop, delay):
            delays.append(delay)
            if len(delays) == 5:
                stop.set()
                retried.set()

        with patch.object(tunnel, "_wait", wait):
            async with self.running():
                await asyncio.wait_for(retried.wait(), 2)
                self.assertEqual(self.states, ["starting", "offline"])
        self.assertEqual(delays, [0.005, 0.01, 0.02, 0.02, 0.02])
        self.assertNotIn(KEY, str(self.states))


class HealthTests(unittest.IsolatedAsyncioTestCase):
    def test_require_recent_success_in_current_process(self):
        for stamp in ("0", "934", "1001", "nan", "bad", "985.5.5", "1e9999"):
            self.assertFalse(tunnel._recent_poll(f"{METRIC} {stamp}", 1000, 900))
        self.assertFalse(tunnel._recent_poll(f"{METRIC} 990", 1000, 999))
        self.assertTrue(tunnel._recent_poll(METRIC + '{channel="main"} 9.99e2', 1000, 999.4))

    async def test_readyz_alone_is_insufficient(self):
        path = MagicMock()
        path.is_socket.return_value = True
        path.is_symlink.return_value = False
        with (
            patch.object(tunnel.httpx, "AsyncHTTPTransport") as transport,
            patch.object(tunnel.httpx, "AsyncClient") as factory,
            patch.object(tunnel.time, "time", return_value=1000),
        ):
            client = factory.return_value.__aenter__.return_value
            ready = MagicMock(status_code=200)
            stale = MagicMock(status_code=200, text=f"{METRIC} 900")
            fresh = MagicMock(status_code=200, text=f"{METRIC} 995")
            client.get = AsyncMock(
                side_effect=[ready, stale, ready, fresh, MagicMock(status_code=403)]
            )
            self.assertFalse(await tunnel._connected(path, 990))
            self.assertTrue(await tunnel._connected(path, 990))
            self.assertFalse(await tunnel._connected(path, 990))
            transport.assert_called_with(uds=str(path), trust_env=False)
            self.assertFalse(factory.call_args.kwargs["follow_redirects"])


if __name__ == "__main__":
    unittest.main()
