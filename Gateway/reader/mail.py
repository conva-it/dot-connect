"""Bounded IMAP wire operations with no persistent message cache."""

import base64
import binascii
import imaplib
import quopri
import re
import unicodedata
from datetime import datetime, timezone


from .parts import plain_part

HEADER_LIMIT = 4096
PART_LIMIT = 16384
TEXT_LIMIT = 8192
MAX_WIRE = 131072
TIMEOUT = 8
MONTHS = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split()


def today():
    return datetime.now(timezone.utc).date()


def stamp(day):
    return f"{day.day:02}-{MONTHS[day.month - 1]}-{day.year}"


def require(ok):
    if not ok:
        raise ValueError()


def uid(value):
    require(re.fullmatch(rb"[1-9][0-9]{0,9}", value) and int(value) <= 4294967295)
    return int(value)


def checked(result):
    status, data = result
    require(status == "OK" and data)
    return data


class BoundedSSL(imaplib.IMAP4_SSL):
    """Cap literals before imaplib allocates them, including unsolicited data."""

    remaining = MAX_WIRE

    def read(self, size):
        require(0 <= size <= min(self.remaining, PART_LIMIT))
        self.remaining -= size
        return super().read(size)

    def readline(self):
        require(self.remaining > 0)
        line = self.file.readline(min(self.remaining, 32768) + 1)
        self.remaining -= len(line)
        require(self.remaining >= 0 and len(line) <= 32768)
        return line

    def _log(self, *args):
        pass  # do not retain IMAP command history, even on failure


def clean(text, maximum):
    text = "".join(c for c in text if c in "\n\t" or unicodedata.category(c)[0] != "C")
    return text.encode("utf-8")[:maximum].decode("utf-8", "ignore")


def fetch(conn, number, item):
    data = checked(conn.uid("FETCH", str(number), f"(UID {item})"))
    expected = b"UID " + str(number).encode()
    # Servers can put the UID before or after the requested attribute.
    if item == "BODYSTRUCTURE":
        require(len(data) == 1 and isinstance(data[0], bytes))
        meta = re.sub(rb"^\d+ \(", b"", data[0], count=1)
        if meta.startswith(expected + b" "):
            meta = meta[len(expected) + 1 :]
            require(meta.endswith(b")"))
            return meta[:-1]
        require(meta.endswith(b" " + expected + b")"))
        return meta[: -len(expected) - 2]
    require(len(data) == 2 and isinstance(data[0], tuple))
    (head, literal), tail = data
    meta = re.sub(rb"^\d+ \(", b"", head, count=1)
    require(
        (meta.startswith(expected + b" BODY[") and tail == b")")
        or (meta.startswith(b"BODY[") and tail == b" " + expected + b")")
    )
    return head, literal


def peek(conn, number, section, limit):
    block = fetch(conn, number, f"BODY.PEEK[{section}]<0.{limit}>")
    require(isinstance(block, tuple) and len(block[1]) <= limit)
    # IMAP servers can quote the header field names in the FETCH response.
    section_pattern = re.escape(section.encode())
    if section.startswith("HEADER.FIELDS ("):
        fields = section.removeprefix("HEADER.FIELDS (").removesuffix(")").encode().split()
        names = [b'(?:"' + re.escape(k) + b'"|' + re.escape(k) + b")" for k in fields]
        section_pattern = rb"HEADER\.FIELDS \(" + b" ".join(names) + rb"\)"
    suffix = rb"BODY\[" + section_pattern + rb"\]<0> \{" + str(len(block[1])).encode() + rb"\}$"
    require(re.search(suffix, block[0], re.I))
    return block[1]


def body(conn, number):
    info = fetch(conn, number, "BODYSTRUCTURE")
    part = plain_part(info) if isinstance(info, bytes) else None
    if not part:
        return {"text": "", "status": "no_supported_plain_text"}
    section, encoding, charset, size = part
    raw = peek(conn, number, section, PART_LIMIT)
    truncated = size > len(raw)
    if encoding == "base64":
        raw = b"".join(raw.split())
        if truncated:
            raw = raw[: len(raw) // 4 * 4]
        try:
            raw = base64.b64decode(raw, validate=True)
        except binascii.Error:
            return {"text": "", "status": "invalid_encoding"}
    elif encoding == "quoted-printable":
        raw = quopri.decodestring(raw)
    value = raw.decode(charset, errors="replace")
    truncated |= len(value.encode()) > TEXT_LIMIT
    return {"text": clean(value, TEXT_LIMIT), "status": "truncated" if truncated else "ok"}


def search_ids(conn, *args):
    rows = checked(conn.uid("SEARCH", *args))
    require(len(rows) == 1 and len(rows[0]) <= 32768)
    return sorted({uid(x) for x in rows[0].split()}, reverse=True)
