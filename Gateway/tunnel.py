"""Private MCP over the pinned OpenAI tunnel client. No listener on a TCP port."""

import asyncio
from contextlib import asynccontextmanager, suppress
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import stat
import sys
import tempfile
import time

import httpx
from transport import serve_socket

_CLIENT = Path(sys.executable).resolve().parents[1] / "Tunnel" / "tunnel-client"
_DIGEST = "3f155c955bc34a52bcb4bca567396d82838c69b68ecf6e89c4657008b6900eb7"
_INTERVAL = 3.0
_START_GRACE = 10.0
_DEADLINE = 45.0
_STALE = 65.0
_BACKOFF = 2.0
_MAX_BACKOFF = 60.0
_TERMINATE_TIMEOUT = 2.0
_POLL = re.compile(r"commands_poll_last_successful_timestamp_seconds(?:\{.*\})?\s+([0-9.eE+-]+)")


def _verify_client():
    # Ignore PATH, environment overrides and older installations outside the app.
    try:
        fd = os.open(_CLIENT, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as binary:
            info = os.fstat(fd)
            if (
                stat.S_ISREG(info.st_mode)
                and info.st_uid in (0, os.getuid())
                and not info.st_mode & 0o6022
                and os.access(_CLIENT, os.X_OK)
                and hashlib.file_digest(binary, "sha256").hexdigest() == _DIGEST
            ):
                return
    except OSError:
        pass
    raise RuntimeError("Tunnel client unavailable")


def _configuration(tunnel_id, runtime):
    if (
        not isinstance(tunnel_id, str)
        or not re.fullmatch(r"tunnel_[a-z0-9]{32}", tunnel_id)
        or not isinstance(runtime, str)
        or not re.fullmatch(r"sk-[A-Za-z0-9_-]{29,509}", runtime)
        or runtime.lower().startswith("sk-admin")
    ):
        raise ValueError("Invalid tunnel configuration")
    return {
        "config_version": 1,
        "control_plane": {"tunnel_id": tunnel_id, "api_key": "env:CONTROL_PLANE_API_KEY"},
        "log": {"level": "error", "format": "json"},
        "admin_ui": {"enabled": False},
        "mcp": {
            "server_urls": [
                {
                    "channel": "main",
                    "url": "http://localhost/mcp",
                    "unix_socket": "env:MCP_UNIX_SOCKET_PATH",
                }
            ],
            "extra_headers": {"X-Internal-Auth": "env:MCP_RUNTIME_HEADER_VALUE"},
            "discovery_extra_headers": {"X-Internal-Auth": "env:MCP_RUNTIME_HEADER_VALUE"},
            "max_concurrent_requests": 1,
        },
    }


def _recent_poll(metrics, now, started):
    for line in metrics.splitlines():
        match = _POLL.fullmatch(line)
        if match:
            try:
                stamp = float(match[1])
            except ValueError:
                continue
            # The client may truncate timestamps to whole seconds.
            if stamp >= int(started) and 0 <= now - stamp <= _STALE:
                return True
    return False


async def _connected(health, started):
    if not health.is_socket() or health.is_symlink():
        return False
    try:
        transport = httpx.AsyncHTTPTransport(uds=str(health), trust_env=False)
        async with (
            asyncio.timeout(2),
            httpx.AsyncClient(
                transport=transport, trust_env=False, timeout=1, follow_redirects=False
            ) as client,
        ):
            response = await client.get("http://localhost/readyz")
            if response.status_code != 200:
                return False
            # /readyz can succeed while the control plane is still rejecting credentials.
            metrics = await client.get("http://localhost/metrics")
            return metrics.status_code == 200 and _recent_poll(metrics.text, time.time(), started)
    except (httpx.HTTPError, TimeoutError, OSError, ValueError):
        return False


async def _stop_child(child):
    if child.returncode is None:
        with suppress(ProcessLookupError):
            child.terminate()
        try:
            await asyncio.wait_for(child.wait(), _TERMINATE_TIMEOUT)
            return
        except TimeoutError:
            with suppress(ProcessLookupError):
                child.kill()
    await child.wait()


async def _launch(folder, path, guard, profile, runtime):
    env = {
        "HOME": str(folder),
        "TMPDIR": str(folder),
        "PATH": "/usr/bin:/bin",
        "MCP_UNIX_SOCKET_PATH": str(path),
        "MCP_RUNTIME_HEADER_VALUE": guard,
        "CONTROL_PLANE_API_KEY": runtime,
    }
    null = asyncio.subprocess.DEVNULL
    try:
        return await asyncio.create_subprocess_exec(
            str(_CLIENT),
            "run",
            "--config",
            str(profile),
            "--mcp.oauth-discovery=disabled",
            "--control-plane.initial-poll-timeout",
            "1s",
            "--health.unix-socket",
            str(folder / "health.sock"),
            cwd=folder,
            env=env,
            stdin=null,
            stdout=null,
            stderr=null,
            close_fds=True,
        )
    finally:
        env.clear()


async def _wait(stop, delay):
    try:
        await asyncio.wait_for(stop.wait(), delay)
    except TimeoutError:
        pass


async def _monitor(path, guard, profile, runtime, emit, stop):
    loop = asyncio.get_running_loop()
    backoff = _BACKOFF
    if not stop.is_set():
        emit("starting")
    while not stop.is_set():
        try:
            # One private health socket per process. Never trust a previous child's poll.
            with tempfile.TemporaryDirectory(prefix="c-", dir=path.parent) as tmp:
                folder = Path(tmp)
                try:
                    await asyncio.to_thread(_verify_client)
                except RuntimeError:
                    if not stop.is_set():
                        emit("failed")
                    return
                if stop.is_set():
                    return
                started = time.time()
                child = await _launch(folder, path, guard, profile, runtime)
                try:
                    launched = loop.time()
                    deadline = launched + _DEADLINE
                    checked = started
                    ready_since = None
                    while child.returncode is None and path.is_socket() and not stop.is_set():
                        connected = await _connected(folder / "health.sock", started)
                        if stop.is_set():
                            return
                        if child.returncode is not None or not path.is_socket():
                            break
                        now = loop.time()
                        # The event loop clock can pause during Mac sleep. Only
                        # recycle a suspended client if its poll is still stale.
                        wall = time.time()
                        suspended = wall - checked > _STALE
                        checked = wall
                        if connected:
                            emit("ready")
                            deadline = now + _START_GRACE
                            if ready_since is None:
                                ready_since = now
                            elif now - ready_since >= 60:
                                backoff = _BACKOFF
                        elif suspended or now >= deadline:
                            emit("offline")
                            break
                        elif ready_since is not None or now - launched >= _START_GRACE:
                            ready_since = None
                            emit("offline")
                        delay = min(_INTERVAL, 0.5) if not connected and now - launched < 4 else _INTERVAL
                        await _wait(stop, delay)
                    if not stop.is_set() and (child.returncode is not None or not path.is_socket()):
                        # Only a missing server socket is fatal. A transient
                        # client exit should leave the supervisor running.
                        if not path.is_socket():
                            emit("failed")
                            return
                        emit("offline")
                finally:
                    await _stop_child(child)
        except OSError:
            if not stop.is_set():
                emit("offline")
        except Exception:
            # No exception, process output, paths, or control-plane data go to the UI.
            if not stop.is_set():
                emit("failed")
            return
        if not stop.is_set():
            await _wait(stop, backoff)
            backoff = min(backoff * 2, _MAX_BACKOFF)


@asynccontextmanager
async def running(tunnel_id, runtime, on_state, service):
    """Call from the owning coroutine. Leaving the context also handles stdin EOF."""
    last = None

    def emit(state):
        nonlocal last
        if state != last:
            last = state
            on_state(state)

    try:
        config = _configuration(tunnel_id, runtime)
    except ValueError:
        emit("failed")
        raise
    with tempfile.TemporaryDirectory(prefix="dc-", dir="/private/tmp") as tmp:
        folder = Path(tmp)
        path, profile = folder / "mcp.sock", folder / "profile.json"
        guard = secrets.token_hex(32)
        with os.fdopen(
            os.open(profile, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w"
        ) as stream:
            json.dump(config, stream)
        async with serve_socket(path, guard, service):
            stop = asyncio.Event()
            task = asyncio.create_task(_monitor(path, guard, profile, runtime, emit, stop))
            try:
                yield
            finally:
                # Do not cancel create_subprocess_exec in the middle of acquiring
                # the child. Let the supervisor finish, terminate and reap it first.
                stop.set()
                try:
                    await asyncio.shield(task)
                except asyncio.CancelledError:
                    await task
                    raise
