"""Synthetic IMAP peer. imaplib still serializes and parses the real wire protocol."""

import imaplib
import re
from dataclasses import dataclass
from datetime import datetime, time, timedelta, timezone
from email.utils import format_datetime

from .mail import today, require


@dataclass(frozen=True)
class Message:
    number: int
    age: int
    subject: str
    text: str
    recipient: str = "demo@example.invalid"
    sender: str = "lab@example.invalid"
    flags: tuple = ()

    @property
    def message_id(self):
        return f"<fixture-{self.number}@example.invalid>"

    @property
    def fields(self):
        date = datetime.combine(today() - timedelta(days=self.age), time(12), timezone.utc)
        return {
            "DATE": format_datetime(date),
            "FROM": self.sender,
            "TO": self.recipient,
            "SUBJECT": self.subject,
            "MESSAGE-ID": self.message_id,
        }


class Fixture:
    def __init__(self, trace=None):
        self.trace = trace
        self.validity = 71
        self.folders = {
            "INBOX": (Message(1, 0, "Sample", "Synthetic message."),),
            "Sent Messages": (Message(3, 0, "Sent sample", "Synthetic outbound message."),),
        }

    def connect(self):
        return Peer(self)


class Peer(imaplib.IMAP4):
    def __init__(self, fixture):
        self.fixture = fixture
        self.pending = None
        super().__init__()

    def open(self, *args, **kwargs):
        self.wire = bytearray(b"* PREAUTH fixture\r\n")

    def shutdown(self):
        self.wire.clear()

    def read(self, size):
        data = bytes(self.wire[:size])
        del self.wire[:size]
        return data

    def readline(self):
        return self.read(self.wire.index(b"\n") + 1)

    def send(self, data):
        if self.pending:
            tag, cmd, size = self.pending
            if self.literal_data is None:
                require(len(data) == size)
                self.literal_data = data.decode()
                return
            require(data == b"\r\n")
            self.pending = None
            self.search(cmd, self.literal_data)
        else:
            require(data.endswith(b"\r\n"))
            tag, cmd = data[:-2].decode("ascii").split(" ", 1)
            if self.fixture.trace is not None:
                self.fixture.trace.append(cmd)
            if cmd == "CAPABILITY":
                self.wire.extend(b"* CAPABILITY IMAP4rev1\r\n")
            elif cmd.startswith("EXAMINE "):
                self.rows = self.fixture.folders[cmd.split('"')[1]]
                self.wire.extend(
                    f"* {len(self.rows)} EXISTS\r\n* OK [UIDVALIDITY {self.fixture.validity}] ok\r\n".encode()
                )
            elif cmd.startswith("UID SEARCH CHARSET UTF-8 "):
                self.pending = tag, cmd, int(cmd.split()[-1].strip("{}"))
                self.literal_data = None
                self.wire.extend(b"+ literal\r\n")
                return
            elif cmd.startswith("UID FETCH "):
                self.fetch(cmd)
            else:
                raise AssertionError("Unexpected IMAP command")
        self.wire.extend(f"{tag} OK completed\r\n".encode())

    def results(self, rows):
        ids = " ".join(str(m.number) for m in rows)
        self.wire.extend(f"* SEARCH {ids}\r\n".encode())

    def search(self, cmd, query):
        raise NotImplementedError

    def fetch(self, cmd):
        number = int(cmd.split()[2])
        m = next(m for m in self.rows if m.number == number)
        prefix = f"* {self.rows.index(m)+1} FETCH (UID {number} "
        if cmd.endswith("(UID BODYSTRUCTURE)"):
            structure = (
                f'(("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "8BIT" '
                f"{len(m.text.encode())} 1 NIL NIL NIL NIL)"
                '("APPLICATION" "PDF" NIL NIL NIL "BASE64" 100 NIL '
                '("ATTACHMENT" ("FILENAME" "sample.pdf"))) "MIXED" NIL NIL)'
            )
            self.wire.extend(f"{prefix}BODYSTRUCTURE {structure})\r\n".encode())
            return
        section, limit = re.search(r"BODY\.PEEK\[(.+)\]<0\.(\d+)>\)$", cmd).groups()
        if section == "1":
            raw = m.text.encode()
        else:
            require(section.startswith("HEADER.FIELDS ("))
            fields = section.split("(")[1][:-1].split()
            raw = ("".join(f"{key}: {m.fields[key]}\r\n" for key in fields) + "\r\n").encode()
        raw = raw[: int(limit)]
        self.wire.extend(f"{prefix}BODY[{section}]<0> {{{len(raw)}}}\r\n".encode() + raw + b")\r\n")
