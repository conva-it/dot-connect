"""Strict inputs, MIME composition and per-account read-only IMAP operations."""

from contextlib import contextmanager
from . import history, files
from email import policy
from email.message import EmailMessage
from email.parser import BytesParser
from email.utils import formatdate
import re
import secrets
import time
import unicodedata

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator
from typing import Literal
from reader import mail
from reader.mail import require


class Inputs(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)


class Search(Inputs):
    query: str = Field(
        default="", max_length=120, description="Omit to list messages without a search term."
    )
    folder: str = Field(default="INBOX", pattern=r"^(INBOX|Sent|Inviata|all|f_[a-f0-9]{32})$")
    field: Literal["subject", "from", "to", "cc", "text"] = "subject"
    days: int = Field(default=0, ge=0, le=3652058, description="Use 0 for the complete history.")
    limit: int = Field(
        default=25,
        ge=1,
        description="Maximum 25 per page. Continue with next_cursor while more is true.",
    )
    cursor: str = Field(default="", pattern=r"^(?:[a-f0-9]{48})?$")

    @field_validator("query")
    @classmethod
    def safe(cls, s):
        require(s.isprintable() and len(s.encode()) <= 360)
        return s.strip()


class Read(Inputs):
    id: str = Field(pattern=r"^[a-f0-9]{48}$")


class Folders(Inputs):
    pass


class Attachment(Read):
    offset: int = Field(default=0, ge=0, le=524288)


class Upload(Inputs):
    file_id: str = Field(pattern=r"^file[-_][a-zA-Z0-9_-]{1,160}$")
    download_url: str = Field(min_length=10, max_length=8192, repr=False)
    file_name: str = Field(default="", max_length=180)
    mime_type: str = Field(default="", max_length=150)


class Prepare(Inputs):
    files: list[Upload] = Field(min_length=1, max_length=5)


class Reference(Read):
    name: str = Field(min_length=1, max_length=180)


def mailbox_address(s):
    require(s == s.strip() and len(s) <= 254 and s.isascii())
    local, domain = s.split("@")
    require(re.fullmatch(r"[a-zA-Z0-9_+.%'-]{1,64}", local))
    require(".." not in local and not local.startswith(".") and not local.endswith("."))
    require(
        re.fullmatch(r"(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[A-Za-z]{2,63}", domain)
    )
    return s


class Send(Inputs):
    to: list[str] = Field(min_length=1, max_length=5)
    cc: list[str] = Field(default_factory=list, max_length=5)
    attachments: list[Reference] = Field(default_factory=list, max_length=5)
    subject: str = Field(min_length=1, max_length=160)
    body: str = Field(min_length=1, max_length=6000)

    @model_validator(mode="after")
    def safe(self):
        recipients = self.to + self.cc
        require(len({mailbox_address(x).lower() for x in recipients}) == len(recipients))
        require(len({r.name.casefold() for r in self.attachments}) == len(self.attachments))
        for ref in self.attachments:
            files.filename(ref.name)
        require(
            self.subject.isprintable()
            and self.subject.strip() == self.subject
            and self.subject.strip()
        )
        require(self.body.strip() and len(self.body.encode()) <= 12000)
        require(all(c == "\n" or c.isprintable() for c in self.body))
        require(not any(unicodedata.bidirectional(c) in {"R", "AL", "AN"} for c in self.subject))
        return self


def compose(sender, args, blobs=()):
    msg = EmailMessage(policy=policy.SMTP)
    msg["From"] = mailbox_address(sender)
    msg["To"] = ", ".join(args.to)
    if args.cc:
        msg["Cc"] = ", ".join(args.cc)
    msg["Subject"] = args.subject
    msg["Date"] = formatdate(localtime=True)
    msg["Message-ID"] = "<" + secrets.token_hex(18) + "@" + sender.split("@")[1] + ">"
    msg.set_content(args.body, charset="utf-8", cte="quoted-printable")
    require([a.addr_spec for a in msg["To"].addresses] == args.to and not msg.is_multipart())
    require(len(blobs) == len(args.attachments))
    for (name, data, typ), ref in zip(blobs, args.attachments):
        require(name == ref.name and typ == files.check(name, data))
        main, sub = typ.split("/")
        msg.add_attachment(data, maintype=main, subtype=sub, filename=name, cte="base64")
    raw = msg.as_bytes()
    # Reject, for example, an RFC 2047 encoded word that silently changes
    # the subject between the approval card and the recipient's mail client.
    decoded = BytesParser(policy=policy.default).parsebytes(raw)
    require(str(decoded["Subject"]) == args.subject)
    require([a.addr_spec for a in decoded["To"].addresses] == args.to)
    require(([a.addr_spec for a in decoded["Cc"].addresses] if decoded["Cc"] else []) == args.cc)
    parts = list(decoded.iter_attachments())
    require(len(parts) == len(blobs) and not decoded["Bcc"])
    for part, (name, data, typ) in zip(parts, blobs):
        require(part.get_filename() == name and part.get_payload(decode=True) == data)
    expected_body = args.body if args.body.endswith("\n") else args.body + "\n"
    require(
        decoded.get_body(preferencelist=("plain",)).get_content().replace("\r\n", "\n")
        == expected_body
    )
    return raw


class Mail:
    """A session owns its handles. Only the native grant supplies the connection settings."""

    def __init__(self, config, connect):
        self.config = config
        self.connect = connect
        self._salt = secrets.token_bytes(16)
        self.handles = {}
        self.pages = {}
        self.attachments = {}

    def clear(self):
        self.handles.clear()
        self.pages.clear()
        self.attachments.clear()

    def record(self):
        require(bool(self.config))
        return self.config

    def discover(self):
        conn = self.connect(self.record())
        try:
            conn.remaining = 1024 * 1024
            return history.folder_map(conn, self._salt)
        finally:
            conn.shutdown()

    def folders(self, user, args):
        items, skipped = self.discover()
        return dict(
            untrusted_mail=True,
            folders=[dict(id=k, name=history.display(v)) for k, v in items.items()],
            skipped=skipped,
        )

    @contextmanager
    def session(self, wire):
        conn = self.connect(self.record())
        try:
            conn.remaining = 512 * 1024
            count = int(mail.checked(conn.select(history.quote(wire), readonly=True))[0])
            require(0 <= count <= 4294967295)
            yield conn, mail.uid(conn.response("UIDVALIDITY")[1][0]), count
        finally:
            conn.shutdown()

    def search(self, user, args):
        return history.search(self, user, args)

    def read(self, user, args):
        owner, wire, validity, n, until = self.handles[args.id]
        require(user == owner and time.monotonic() < until)
        with self.session(wire) as (conn, current, _):
            require(current == validity)
            result = mail.body(conn, n)
            if self.config.get("allowAttachments") is not True:
                return {"untrusted_mail": True, **result}
            result["attachments"] = []
            try:
                descriptions = files.describe(mail.fetch(conn, n, "BODYSTRUCTURE"))
            except (ValueError, TypeError, IndexError):
                descriptions = []
                result["attachments_incomplete"] = True
            for section, name, encoding, size in descriptions:
                info = dict(name=name, encoded_bytes=size)
                try:
                    files.filename(name)
                    require(0 < size <= 8 * 1024 * 1024)
                    info["id"] = history.remember(
                        self.attachments,
                        (owner, wire, validity, n, section, name, encoding, size),
                        500,
                    )
                except ValueError:
                    info["unsupported"] = True
                result["attachments"].append(info)
            return {"untrusted_mail": True, **result}

    def attachment(self, user, args):
        require(self.config.get("allowAttachments") is True)
        owner, wire, validity, n, section, name, encoding, size, until = self.attachments[args.id]
        require(user == owner and time.monotonic() < until)
        with self.session(wire) as (conn, current, _):
            require(current == validity)
            require(
                (section, name, encoding, size)
                in files.describe(mail.fetch(conn, n, "BODYSTRUCTURE"))
            )
            data = files.fetch_bytes(conn, n, section, encoding, size)
        typ = files.check(name, data)
        result = {"untrusted_mail": True, "name": name}
        if typ.startswith("image/"):
            require(len(data) <= 1024 * 1024 and not args.offset)
            result["image_type"] = typ
        else:
            text = mail.clean(files.extract(name, data), 524288)
            result["text"] = text[args.offset : args.offset + 12000]
            result["status"] = "ok" if text.strip() else "no_extractable_text"
            if args.offset + 12000 < len(text):
                result["next_offset"] = args.offset + 12000
            if len(text.encode()) >= 524284:
                result["possibly_truncated"] = True
        return result, [(name, data)]
