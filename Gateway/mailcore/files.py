"""One chat's short-lived attachments. No paths, caller-selected hosts or remote images."""

import base64
from email.header import decode_header, make_header
from io import BytesIO
import quopri
import re
import secrets
import subprocess
import time
from urllib.parse import urlsplit, parse_qs, unquote
from zipfile import ZipFile
from xml.etree import ElementTree

from reader import mail, parts
from reader.mail import require
from settings import attachment_helper

MAX_FILE = 5 * 1024 * 1024
MAX_TOTAL = 10 * 1024 * 1024
OFFICE = "application/vnd.openxmlformats-officedocument."
TYPES = {
    "pdf": "application/pdf",
    "txt": "text/plain",
    "csv": "text/csv",
    "png": "image/png",
    "jpg": "image/jpeg",
    "jpeg": "image/jpeg",
    "docx": OFFICE + "wordprocessingml.document",
    "xlsx": OFFICE + "spreadsheetml.sheet",
    "pptx": OFFICE + "presentationml.presentation",
}


def filename(name):
    require(
        isinstance(name, str)
        and 1 <= len(name) <= 180
        and name.isprintable()
        and name == name.strip()
        and not name.startswith(".")
        and not set(name) & set("/\\:")
    )
    ext = name.rsplit(".", 1)[-1].lower()
    require("." in name and ext in TYPES)
    return ext


def check(name, data):
    ext = filename(name)
    require(0 < len(data) <= MAX_FILE)
    if ext in ("txt", "csv"):
        require(b"\x00" not in data)
    elif ext in ("docx", "xlsx", "pptx"):
        part = {
            "docx": "word/document.xml",
            "xlsx": "xl/workbook.xml",
            "pptx": "ppt/presentation.xml",
        }[ext]
        with ZipFile(BytesIO(data)) as z:
            require(part in z.namelist() and len(z.infolist()) <= 3000)
            require(not any(n.lower().endswith("vbaproject.bin") for n in z.namelist()))
    else:
        require(
            data.startswith(
                {
                    "pdf": b"%PDF-",
                    "jpg": b"\xff\xd8\xff",
                    "jpeg": b"\xff\xd8\xff",
                    "png": b"\x89PNG\r\n\x1a\n",
                }[ext]
            )
        )
    return TYPES[ext]


def check_url(file):
    # The host can issue a signed object path unrelated to the public file ID.
    # Restrict the origin before making a request. No cookies or redirects.
    url = file.download_url
    require(url.isascii() and all(32 < ord(c) < 127 for c in url) and "\\" not in url)
    parsed = urlsplit(url)
    if parsed.scheme != "https" or parsed.fragment:
        raise FileError("unsupported_file_scheme")
    host = parsed.netloc.lower()
    query = parse_qs(parsed.query, max_num_fields=100)
    signed = any(
        len(value) >= 12
        for key, values in query.items()
        if key.lower() in {"sig", "signature", "x-amz-signature", "x-goog-signature", "token"}
        for value in values
    )
    path = unquote(parsed.path)
    require(path.startswith("/") and path.isprintable() and ".." not in path.split("/"))
    if re.fullmatch(r"(?:[a-z0-9-]+\.)+oaiusercontent\.com", host):
        require(parsed.query and len(path) > 1)
        if not (signed or file.file_id in path.split("/")):
            raise FileError("unsupported_file_signature")
    elif host == "chatgpt.com":
        if not (
            path == "/backend-api/estuary/content" and query.get("id") == [file.file_id] and signed
        ):
            raise FileError("unsupported_chatgpt_file_path")
    elif re.fullmatch(r"[a-z0-9]+\.blob\.core\.windows\.net", host):
        raise FileError("unsupported_blob_origin")
    else:
        raise FileError("unsupported_file_origin")
    return url


def parameters(pairs):
    if not isinstance(pairs, list):
        return {}
    return {
        k.lower(): v
        for k, v in zip(pairs[::2], pairs[1::2])
        if isinstance(k, str) and isinstance(v, str)
    }


def describe(raw):
    # Preserve case in filenames, unlike the text-only BODYSTRUCTURE reader.
    require(raw[:14].upper() == b"BODYSTRUCTURE ")
    wire = raw[14:]
    stack = [[]]
    pos = 0
    while pos < len(wire):
        if wire[pos] == 32:
            pos += 1
            continue
        token = parts.TOKEN.match(wire, pos)
        require(token and len(stack) < 20)
        value = token.group()
        pos = token.end()
        if value == b"(":
            stack.append([])
        elif value == b")":
            node = stack.pop()
            stack[-1].append(node)
        else:
            stack[-1].append(
                re.sub(rb"\\(.)", rb"\1", value.strip(b'"')).decode("utf-8", "replace")
            )
    require(len(stack) == 1 and len(stack[0]) == 1)

    def walk(node, prefix):
        if isinstance(node[0], list):
            for i, child in enumerate(node, 1):
                if not isinstance(child, list):
                    break
                yield from walk(child, prefix + str(i) + ".")
            return
        if len(node) < 7 or node[0].lower() == "message":
            return
        disp = next(
            (
                v
                for v in node[7:]
                if isinstance(v, list)
                and v
                and isinstance(v[0], str)
                and v[0].lower() in ("attachment", "inline")
            ),
            None,
        )
        name = parameters(disp[1] if disp and len(disp) > 1 else None).get(
            "filename"
        ) or parameters(node[2]).get("name")
        if not name and (not disp or disp[0].lower() != "attachment"):
            return
        name = name or "attachment"
        try:
            name = str(make_header(decode_header(name)))
        except Exception:
            pass
        name = mail.clean(name, 240)
        yield prefix.rstrip(".") or "1", name, node[5].lower(), int(node[6])

    return list(walk(stack[0][0], ""))


def fetch_bytes(conn, n, section, encoding, size):
    require(0 < size <= 8 * 1024 * 1024 and re.fullmatch(r"[1-9]\d*(?:\.[1-9]\d*)*", section))
    conn.remaining = 9 * 1024 * 1024
    raw = bytearray()
    start = time.monotonic()
    while len(raw) < size:
        require(time.monotonic() - start < 38)
        offset = len(raw)
        chunk = min(mail.PART_LIMIT, size - offset)
        head, data = mail.fetch(conn, n, f"BODY.PEEK[{section}]<{offset}.{chunk}>")
        require(
            len(data) == chunk and head.endswith(f"BODY[{section}]<{offset}> {{{chunk}}}".encode())
        )
        raw.extend(data)
    if encoding == "base64":
        return base64.b64decode(b"".join(raw.split()), validate=True)
    if encoding == "quoted-printable":
        return quopri.decodestring(bytes(raw))
    require(encoding in ("binary", "7bit", "8bit"))
    return bytes(raw)


def office(data, ext):
    # Do not resolve external relationships, macros, entities or embedded objects.
    result = []
    budget = 12 * 1024 * 1024
    with ZipFile(BytesIO(data)) as z:

        def xml(path):
            nonlocal budget
            budget -= z.getinfo(path).file_size
            require(budget >= 0)
            raw = z.read(path)
            require(
                b"\0" not in raw
                and b"<!DOCTYPE" not in raw.upper()
                and b"<!ENTITY" not in raw.upper()
            )
            return ElementTree.fromstring(raw.decode("utf-8-sig"))

        if ext == "xlsx":
            strings = []
            if "xl/sharedStrings.xml" in z.namelist():
                strings = ["".join(item.itertext()) for item in xml("xl/sharedStrings.xml")]
            for path in sorted(z.namelist()):
                if re.fullmatch("xl/worksheets/sheet[0-9]+[.]xml", path):
                    result.append(path)
                    for row in xml(path).iterfind(".//{*}row"):
                        line = []
                        for cell in row.findall("{*}c"):
                            value = cell.findtext("{*}v", "")
                            if cell.get("t") == "s" and value.isdigit():
                                value = strings[int(value)]
                            if cell.get("t") == "inlineStr":
                                value = "".join(cell.itertext())
                            require(len(value) <= 32768)
                            line.append(cell.get("r", "") + " " + value)
                            budget -= len(line[-1])
                            require(budget >= 0)
                        result.append("\t".join(line))
        else:
            for path in sorted(z.namelist()):
                if (ext == "docx" and path == "word/document.xml") or (
                    ext == "pptx" and re.fullmatch("ppt/slides/slide[0-9]+[.]xml", path)
                ):
                    for para in xml(path).iterfind(".//{*}p"):
                        result.append("".join(e.text or "" for e in para.iterfind(".//{*}t")))
    return "\n".join(result)


def extract(name, data):
    ext = filename(name)
    if ext == "pdf":
        out = subprocess.run(
            [str(attachment_helper())],
            input=data,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=10,
            env={"PATH": "/usr/bin:/bin"},
            check=True,
        )
        return out.stdout.decode("utf-8", "replace")
    if ext in ("docx", "xlsx", "pptx"):
        return office(data, ext)
    try:
        return data.decode("utf-8-sig")
    except UnicodeError:
        return data.decode("cp1252", "replace")


class Staged:
    def __init__(self):
        self.items = {}

    def add(self, owner, name, data):
        typ = check(name, data)
        for key, (peer, old, blob, _, until) in list(self.items.items()):
            if until <= time.monotonic():
                self.items.pop(key, None)
            elif owner == peer and name == old and data == blob:
                return {"id": key, "name": name, "bytes": len(data)}
        require(sum(len(x[2]) for x in self.items.values()) + len(data) <= 2 * MAX_TOTAL)
        key = secrets.token_hex(24)
        self.items[key] = (owner, name, data, typ, time.monotonic() + 600)
        return {"id": key, "name": name, "bytes": len(data)}

    def resolve(self, owner, refs):
        files = []
        for ref in refs:
            peer, name, data, typ, until = self.items[ref.id]
            require(owner == peer and until > time.monotonic() and name == ref.name)
            files.append((name, data, typ))
        require(sum(len(data) for _, data, _ in files) <= MAX_TOTAL)
        return files


class FileError(ValueError):
    pass
