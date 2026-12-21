"""Streamable HTTP on a private macOS Unix socket."""

import asyncio
from contextlib import asynccontextmanager
import hmac
import json
import socket

import mcp.types as types
from mcp.server.streamable_http_manager import StreamableHTTPSessionManager
from mcp.server.transport_security import TransportSecuritySettings
from starlette.requests import Request
from starlette.responses import Response
import uvicorn
from catalog import TOOLS, server

LIMIT = 65536


def _unique_fields(pairs):
    # Reject ambiguous frames before the SDK gets a second chance to parse them.
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError()
    return result


def endpoint(guard, service):
    manager = StreamableHTTPSessionManager(
        service.server() if hasattr(service, "server") else server(service),
        stateless=True,
        json_response=True,
        max_request_body_size=LIMIT,
        security_settings=TransportSecuritySettings(
            enable_dns_rebinding_protection=True, allowed_hosts=["localhost"], allowed_origins=[]
        ),
    )

    async def handle(scope, receive, send):
        if scope["type"] == "lifespan":
            await receive()
            async with manager.run():
                await send({"type": "lifespan.startup.complete"})
                await receive()
            await send({"type": "lifespan.shutdown.complete"})
            return
        req = Request(scope, receive)

        async def reject(status):
            await Response(status_code=status, headers={"Cache-Control": "no-store"})(
                scope, receive, send
            )

        if (
            scope["path"] != "/mcp"
            or scope["query_string"]
            or "origin" in req.headers
            or req.headers.getlist("host") != ["localhost"]
        ):
            return await reject(403)
        values = req.headers.getlist("x-internal-auth")
        if len(values) != 1 or not hmac.compare_digest(values[0].encode("latin1"), guard.encode()):
            return await reject(401)
        if req.method != "POST":
            return await reject(405)
        try:
            raw = bytearray()
            async with asyncio.timeout(5):
                async for chunk in req.stream():
                    if len(raw) + len(chunk) > LIMIT:
                        return await reject(413)
                    raw.extend(chunk)
            frame = json.loads(raw.decode("utf-8"), object_pairs_hook=_unique_fields)
            if not isinstance(frame, dict) or set(frame) - {"jsonrpc", "method", "id", "params"}:
                return await reject(400)
            if frame.get("jsonrpc") != "2.0" or frame.get("method") not in {
                "initialize",
                "notifications/initialized",
                "ping",
                "tools/list",
                "tools/call",
            }:
                return await reject(400)
            if frame["method"] == "tools/call":
                if type(frame.get("id")) not in (str, int):
                    return await reject(400)
                params = frame["params"]
                if (
                    set(params) - {"name", "arguments", "_meta"}
                    or params["name"] not in getattr(service, "tools", TOOLS)
                    or not isinstance(params["arguments"], dict)
                ):
                    return await reject(400)
            types.JSONRPCMessage.model_validate(frame)
        except Exception:
            return await reject(400)

        sent = False

        async def replay():
            nonlocal sent
            if sent:
                return await receive()
            sent = True
            return {"type": "http.request", "body": bytes(raw), "more_body": False}

        failed = False

        async def output(event):
            nonlocal failed
            if event["type"] == "http.response.start":
                if event["status"] >= 400:
                    failed = True
                    return await reject(event["status"])
                event["headers"].append((b"cache-control", b"no-store"))
            if not failed:
                await send(event)

        await manager.handle_request(scope, replay, output)

    return handle


@asynccontextmanager
async def serve_socket(path, guard, service):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
        listener.bind(str(path))
        path.chmod(0o600)
        cfg = uvicorn.Config(
            endpoint(guard, service),
            lifespan="on",
            access_log=False,
            log_config=None,
            proxy_headers=False,
            ws="none",
            server_header=False,
            timeout_keep_alive=4,
            limit_concurrency=8,
        )
        server = uvicorn.Server(cfg)
        task = asyncio.create_task(server.serve(sockets=[listener]))
        try:
            async with asyncio.timeout(5):
                while not server.started:
                    if task.done():
                        raise RuntimeError("Unable to start private socket")
                    await asyncio.sleep(0.01)
            yield
        finally:
            server.should_exit = True
            await task
