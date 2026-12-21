"""One revocable mail account. No default Keychain reader, disk cache, or SMTP retries."""

import asyncio
import base64
import hashlib
import http.client
import ipaddress
import json
import re
import secrets
import smtplib
import socket
import ssl
import threading
import time
from email.message import Message
from urllib.parse import urlsplit
from uuid import UUID

import certifi
from mcp import types
from mailcore import files, mailbox
from reader import mail
from reader.mail import require

MODELS = {
    "list_folders": mailbox.Folders,
    "search_mail": mailbox.Search,
    "read_mail": mailbox.Read,
    "read_attachment": mailbox.Attachment,
    "prepare_files": mailbox.Prepare,
    "send_email": mailbox.Send,
}

_RESERVED = tuple(
    map(
        ipaddress.ip_network,
        (
            "192.0.0.0/24",
            "192.88.99.0/24",
            "2001::/23",
            "2002::/16",
            "3fff::/20",
        ),
    )
)
_GLOBAL_V6 = ipaddress.ip_network("2000::/3")


def _host(host):
    require(isinstance(host, str) and host.isascii() and len(host) <= 253)
    labels = host.lower().split(".")
    require(
        len(labels) > 1
        and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", x) for x in labels)
    )
    require(re.fullmatch(r"[a-z]{2,63}|xn--[a-z0-9-]+", labels[-1]))
    require(
        labels[-1]
        not in {
            "localhost",
            "local",
            "internal",
            "localdomain",
            "home",
            "invalid",
            "test",
            "onion",
            "lan",
            "arpa",
            "example",
        }
    )
    return host.lower()


def _pinned(host, port, timeout):
    """Check all answers, then connect to one of those exact IPs without resolving again."""
    host = _host(host)
    end = time.monotonic() + timeout
    addresses = socket.getaddrinfo(host + ".", port, type=socket.SOCK_STREAM)
    for family, _, _, _, addr in addresses:
        ip = ipaddress.ip_address(addr[0])
        require(family in (socket.AF_INET, socket.AF_INET6) and addr[1] == port)
        require(ip.is_global and not ip.is_multicast and not any(ip in net for net in _RESERVED))
        if ip.version == 6:
            require(ip in _GLOBAL_V6 and not ip.scope_id and not addr[3])
    for family, kind, proto, _, addr in addresses:
        remaining = end - time.monotonic()
        require(remaining > 0)
        sock = socket.socket(family, kind, proto)
        try:
            sock.settimeout(remaining)
            sock.connect(addr)
            return sock
        except OSError:
            sock.close()
    raise OSError()


def _context():
    # Construct explicitly so SSLKEYLOGFILE from a launch environment cannot
    # cause TLS session secrets to be logged by create_default_context().
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.load_verify_locations(cafile=certifi.where())
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    return context


def _secure(host, port, timeout, context):
    sock = _pinned(host, port, timeout)
    try:
        return context.wrap_socket(sock, server_hostname=host)
    except Exception:
        sock.close()
        raise


class _IMAP(mail.BoundedSSL):
    def _create_socket(self, timeout):
        return _secure(self.host, self.port, timeout, self.ssl_context)


def _imap(config):
    conn = _IMAP(config["imapHost"], 993, ssl_context=_context(), timeout=mail.TIMEOUT)
    try:
        login, password = config["login"], config["password"]
        if "AUTH=PLAIN" in conn.capabilities:
            conn.authenticate("PLAIN", lambda _: b"\0" + login.encode() + b"\0" + password.encode())
        else:
            require("LOGINDISABLED" not in conn.capabilities)
            conn.login(conn._quote(login), password)
        require(conn.state == "AUTH")
        return conn
    except Exception:
        conn.shutdown()
        raise


class _SMTP(smtplib.SMTP):
    def _get_socket(self, host, port, timeout):
        if port == 465:
            return _secure(host, port, timeout, _context())
        require(port == 587)
        return _pinned(host, port, timeout)

    def login(self, user, password):
        # Match the account verifier. smtplib.login retries other mechanisms after
        # rejection and assumes ASCII credentials, which is unsuitable here.
        require(isinstance(self.sock, ssl.SSLSocket))
        mechanisms = self.esmtp_features.get("auth", "").upper().split()

        def encoded(value):
            return base64.b64encode(value.encode("utf-8")).decode("ascii")

        if "PLAIN" in mechanisms:
            response = self.docmd("AUTH", "PLAIN " + encoded("\0" + user + "\0" + password))
        elif "LOGIN" in mechanisms:
            require(self.docmd("AUTH", "LOGIN")[0] == 334)
            require(self.docmd(encoded(user))[0] == 334)
            response = self.docmd(encoded(password))
        else:
            raise ValueError()
        require(response[0] == 235)
        return response


def _deliver(config, recipients, raw, revoked, pre_submit=None):
    require(not revoked.is_set())
    smtp = _SMTP(
        config["smtpHost"], config["smtpPort"], timeout=mail.TIMEOUT, local_hostname="localhost"
    )
    try:
        require(smtp.ehlo()[0] == 250)
        if config["smtpPort"] == 587:
            require(smtp.starttls(context=_context())[0] == 220)
            require(smtp.ehlo()[0] == 250)
        require(not revoked.is_set())
        smtp.login(config["smtpLogin"], config["smtpPassword"])
        require(not revoked.is_set())
        # A grant can change while the socket connects or SMTP authenticates.
        if pre_submit is not None and (pre_submit() is not True or revoked.is_set()):
            return _status("cancelled")
        refused = smtp.sendmail(config["email"], recipients, raw)
        return _status(
            "partial" if refused else "accepted", accepted_count=len(recipients) - len(refused)
        )
    finally:
        smtp.close()


class _Download(http.client.HTTPSConnection):
    def connect(self):
        self.sock = _secure(self.host, 443, self.timeout, self._context)


def _download(upload):
    # Reuse the signed ChatGPT URL allowlist. No redirects, cookies, proxies or local paths.
    url = urlsplit(files.check_url(upload))
    conn = _Download(url.hostname, timeout=mail.TIMEOUT, context=_context())
    try:
        end = time.monotonic() + 20
        conn.request("GET", url.path + "?" + url.query, headers={"Accept-Encoding": "identity"})
        with conn.getresponse() as response:
            require(
                response.status == 200
                and response.getheader("Content-Encoding", "identity") == "identity"
            )
            name = upload.file_name
            if not name:
                headers = Message()
                headers["Content-Disposition"] = response.getheader("Content-Disposition", "")
                name = headers.get_filename()
            files.filename(name)
            data = bytearray()
            while chunk := response.read(65536):
                require(len(data) + len(chunk) <= files.MAX_FILE and time.monotonic() < end)
                data.extend(chunk)
            return name, bytes(data)
    finally:
        conn.close()


def _prepare(args):
    items = []
    total = 0
    for upload in args.files:
        name, data = _download(upload)
        files.check(name, data)
        total += len(data)
        require(total <= files.MAX_TOTAL)
        items.append((name, data))
    return {"status": "prepared", "no_smtp": True}, items


def _status(status, **extra):
    return {"status": status, "retry": False, **extra}


def _preview(config, args, blobs):
    attachments = "\n".join(f"{name} ({len(data)} bytes)" for name, data, _ in blobs) or "none"
    return (
        f"Account\n{config['name']}\n\nFrom\n{config['email']}\n\n"
        f"To\n{', '.join(args.to)}\n\nCC\n{', '.join(args.cc) or 'none'}\n\n"
        f"Attachments\n{attachments}\n\nSubject\n{args.subject}\n\n"
        f"Full message\n{args.body}\n\n— End of message —\nNo blind copies."
    )


def simulation(args):
    return (
        args.to == ["test@example.invalid"]
        and args.subject == "Confirmation test"
        and args.body == "Simulation only"
        and all(x.lower().endswith(".invalid") for x in args.cc)
    )


class MailAdapter:
    """Keep alive across calls. Replace the whole adapter after a settings or account change."""

    @staticmethod
    def _checked(config):
        cfg = dict(config)
        require(str(UUID(cfg["id"])) == cfg["id"].lower())
        require(cfg.get("enabled", True) is True and cfg["name"].isprintable())
        mailbox.mailbox_address(cfg["email"])
        cfg["login"] = cfg.get("login") or cfg["email"]
        cfg["imapHost"] = _host(cfg["imapHost"])
        require(cfg["imapPort"] == 993)
        if cfg.get("allowSend") is True:
            cfg["smtpHost"] = _host(cfg["smtpHost"])
            require(cfg["smtpPort"] in (465, 587))
            cfg["smtpLogin"] = cfg.get("smtpLogin") or cfg["login"]
            cfg["smtpPassword"] = cfg.get("smtpPassword") or cfg["password"]
        for key in ("login", "password", "smtpLogin", "smtpPassword"):
            if key.startswith("smtp") and cfg.get("allowSend") is not True:
                continue
            require(isinstance(cfg[key], str) and cfg[key] and cfg[key].isprintable())
        return cfg

    @staticmethod
    def _binding(cfg):
        # Do not let a stale grant move handles or drafts to a different
        # mailbox, even if a native configuration reuses its UUID.
        fields = (
            "id",
            "email",
            "login",
            "imapHost",
            "imapPort",
            "smtpHost",
            "smtpPort",
            "smtpLogin",
            "allowSend",
            "allowAttachments",
        )
        return hashlib.sha256(json.dumps([cfg.get(k) for k in fields]).encode()).digest()

    def __init__(self, config, approve=None, pre_submit=None):
        cfg = self._checked(config)
        self._scope = self._binding(cfg)
        self._config = cfg
        self._approve = approve
        self._pre_submit = pre_submit
        self._reader = mailbox.Mail(cfg, _imap)
        self._staged = files.Staged()
        self._attempts = {}
        self._revoked = threading.Event()
        self._sending = None
        self._busy = False

    def release(self):
        """Drop per-call credentials and callbacks, preserving opaque handles only."""
        self._config.clear()
        self._approve = self._pre_submit = None

    def reauthorize(self, config, approve, pre_submit):
        require(not self._config and not self._busy and not self._revoked.is_set())
        cfg = self._checked(config)
        require(self._binding(cfg) == self._scope)
        self._config = self._reader.config = cfg
        self._approve, self._pre_submit = approve, pre_submit

    def validate_preview(self, args, owner):
        require(self._config.get("allowSend") is True and not self._revoked.is_set())
        require(not args.attachments or self._config.get("allowAttachments") is True)
        blobs = self._staged.resolve(owner, args.attachments)
        mailbox.compose(self._config["email"], args, blobs)

    def clear(self):
        self._revoked.set()
        if self._sending is not None:
            self._sending.set()
        self._reader.clear()
        self._staged.items.clear()
        self._attempts.clear()
        self.release()

    async def call(self, action, args, owner):
        if self._revoked.is_set() or not isinstance(owner, bytes) or not owner:
            return _status("unavailable")
        if self._busy:
            return _status("busy")
        if not self._config:
            return _status("unavailable")
        self._busy = True
        try:
            try:
                require(isinstance(args, dict))
                request = MODELS[action].model_validate(args)
            except Exception:
                return _status("invalid_arguments")
            if action == "send_email" and self._config.get("allowSend") is not True:
                return _status("send_disabled")
            if action in ("read_attachment", "prepare_files") or (
                action == "send_email" and request.attachments
            ):
                if self._config.get("allowAttachments") is not True:
                    return _status("attachments_disabled")
            if action == "send_email":
                return await self._send(request, owner)
            try:
                async with asyncio.timeout(60):
                    result = await self._read(action, request, owner)
                    require(not self._revoked.is_set())
                    return result
            except (TimeoutError, asyncio.CancelledError) as error:
                # The worker may still be unwinding. Discard its handles without
                # disabling the account for every subsequent request.
                if not self._revoked.is_set():
                    self._reader = mailbox.Mail(self._config, _imap)
                if isinstance(error, asyncio.CancelledError):
                    raise
                return _status("timeout")
        except Exception:
            return _status("unavailable")
        finally:
            self._busy = False
            if self._revoked.is_set():
                self.clear()

    async def _read(self, action, args, owner):
        if action == "prepare_files":
            result, items = await asyncio.to_thread(_prepare, args)
        elif action == "read_attachment":
            result, items = await asyncio.to_thread(self._reader.attachment, owner, args)
        else:
            method = {
                "list_folders": self._reader.folders,
                "search_mail": self._reader.search,
                "read_mail": self._reader.read,
            }[action]
            result = await asyncio.to_thread(method, owner, args)
            return result
        require(not self._revoked.is_set())
        result["prepared"] = []
        for name, data in items:
            ref = self._staged.add(owner, name, data)
            asyncio.get_running_loop().call_later(600, self._staged.items.pop, ref["id"], None)
            result["prepared"].append(ref)
        mime = result.pop("image_type", None)
        if mime:
            return types.CallToolResult(
                structuredContent=result,
                content=[
                    types.TextContent(type="text", text=json.dumps(result)),
                    types.ImageContent(
                        type="image", mimeType=mime, data=base64.b64encode(items[0][1]).decode()
                    ),
                ],
            )
        return result

    async def _send(self, args, owner):
        blobs = self._staged.resolve(owner, args.attachments)
        raw = mailbox.compose(self._config["email"], args, blobs)
        recipients = args.to + args.cc
        if simulation(args):
            return _status(
                "simulated_no_smtp",
                cc_count=len(args.cc),
                file_count=len(blobs),
                receipt=str(100000 + secrets.randbelow(900000)),
            )
        if any(x.lower().endswith(".invalid") for x in recipients):
            return _status("invalid_destination")
        canonical = args.model_dump()
        canonical["attachments"] = [
            (name, hashlib.sha256(data).hexdigest()) for name, data, _ in blobs
        ]
        digest = hashlib.sha256(json.dumps(canonical).encode()).digest()
        now = time.monotonic()
        self._attempts = {key: expiry for key, expiry in self._attempts.items() if expiry > now}
        if digest in self._attempts:
            return _status("duplicate_blocked")
        async with asyncio.timeout(180):
            if (
                not self._approve
                or await self._approve(_preview(self._config, args, blobs)) is not True
            ):
                return _status("cancelled")
        require(
            not self._revoked.is_set() and self._staged.resolve(owner, args.attachments) == blobs
        )
        self._attempts[digest] = time.monotonic() + 3600
        self._sending = threading.Event()
        try:
            async with asyncio.timeout(90):
                return await asyncio.to_thread(
                    _deliver, self._config, recipients, raw, self._sending, self._pre_submit
                )
        except Exception:
            return _status("delivery_unconfirmed")
        finally:
            # Also runs when the HTTP client cancels while SMTP is still connecting.
            self._sending.set()
            self._sending = None
