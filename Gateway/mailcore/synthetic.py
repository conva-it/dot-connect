"""IMAP peer for offline tests and the built-in self-check. All names and payloads are synthetic."""

from dataclasses import dataclass
import base64
from datetime import datetime
import re
from reader.fixture import Fixture, Peer, Message, today, require


@dataclass(frozen=True)
class Sample(Message):
    cc: str = "team@example.invalid"
    attachment: bytes = b"Synthetic attachment"
    filename: str = "Test.txt"


class Mailboxes(Fixture):
    def connect(self):
        return Session(self)


class Session(Peer):
    def done(self, tag):
        self.wire.extend(f"{tag} OK completed\r\n".encode())

    def send(self, data):
        if not self.pending:
            tag, cmd = data[:-2].decode("ascii").split(" ", 1)
            if cmd.startswith("LIST "):
                self.fixture.trace.append(cmd)
                for name in self.fixture.folders:
                    self.wire.extend(f'* LIST () "/" "{name}"\r\n'.encode())
                self.wire.extend(b'* LIST (\\Noselect) "/" "Container"\r\n')
                return self.done(tag)
            if cmd.startswith("UID SEARCH ") and cmd.endswith(" ALL"):
                self.fixture.trace.append(cmd)
                self.search(cmd, "")
                return self.done(tag)
        super().send(data)

    def search(self, cmd, query):
        args = cmd.split()
        start, end = map(int, args[4 if query else 2].split(":"))
        upper = int(args[args.index("UID", 2) + 1].split(":")[1])
        age = 10**8
        if "SINCE" in args:
            age = (
                today() - datetime.strptime(args[args.index("SINCE") + 1], "%d-%b-%Y").date()
            ).days
        hits = []
        for m in self.rows[start - 1 : end]:
            if m.number > upper or m.age > age:
                continue
            fields = m.fields
            fields["CC"] = getattr(m, "cc", "")
            fields["TEXT"] = " ".join(fields.values()) + " " + m.text
            if not query or query.casefold() in fields[args[-2]].casefold():
                hits.append(m)
        self.results(hits)

    def fetch(self, cmd):
        number = int(cmd.split()[2])
        m = next(m for m in self.rows if m.number == number)
        prefix = f"* {self.rows.index(m)+1} FETCH (UID {number} "
        if "HEADER.FIELDS" in cmd:
            section = cmd.split("PEEK[")[1].split("]")[0]
            raw = (
                "".join(
                    f"{k}: {v}\r\n"
                    for k, v in dict(m.fields, CC=getattr(m, "cc", "")).items()
                    if k in section.split("(")[1].split(")")[0].split()
                ).encode()
                + b"\r\n"
            )
            self.wire.extend(
                f"{prefix}BODY[{section}]<0> {{{len(raw)}}}\r\n".encode() + raw + b")\r\n"
            )
        elif isinstance(m, Sample) and cmd.endswith("BODYSTRUCTURE)"):
            enc = base64.b64encode(m.attachment)
            structure = (
                f'(("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "8BIT" '
                f"{len(m.text.encode())} 1 NIL NIL NIL NIL)"
                f'("APPLICATION" "OCTET-STREAM" NIL NIL NIL "BASE64" {len(enc)} NIL '
                f'("ATTACHMENT" ("FILENAME" "{m.filename}"))) "MIXED" NIL NIL)'
            )
            self.wire.extend(f"{prefix}BODYSTRUCTURE {structure})\r\n".encode())
        elif "PEEK[2]" in cmd:
            start, count = map(int, re.search(r"<(\d+)\.(\d+)>", cmd).groups())
            data = base64.b64encode(m.attachment)[start : start + count]
            self.wire.extend(
                f"{prefix}BODY[2]<{start}> {{{len(data)}}}\r\n".encode() + data + b")\r\n"
            )
        else:
            super().fetch(cmd)
