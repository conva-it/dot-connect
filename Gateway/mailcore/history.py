"""IMAP LIST and incremental history search. No message bodies or persistent index."""

import base64
from datetime import timedelta
import hashlib
from email import policy
from email.parser import BytesHeaderParser
import re
import secrets
import time
from reader import mail
from reader.mail import require

FOLDERS = {"INBOX": "INBOX", "Sent": "Sent"}
PAGE = 25
WINDOW = 1000


def display(wire):
    def decode(match):
        if not match[1]:
            return "&"
        data = match[1].replace(",", "/")
        return base64.b64decode(data + "=" * (-len(data) % 4), validate=True).decode("utf-16-be")

    try:
        return mail.clean(re.sub(r"&([a-zA-Z0-9+,]*)-", decode, wire), 512)
    except (ValueError, UnicodeError):
        return wire


def folder_map(conn, salt):
    parsed = {}
    skipped = 0
    for line in mail.checked(conn.list('""', '"*"')):
        if not isinstance(line, bytes):
            skipped += 1
            continue
        m = re.fullmatch(rb'\(([^)]*)\) (?:NIL|"(?:[^"\\]|\\.)*") (.+)', line)
        if not m:
            skipped += 1
            continue
        if b"\\noselect" in m[1].lower().split():
            continue
        value = m[2]
        if value.startswith(b'"') and value.endswith(b'"'):
            value = re.sub(rb'\\(["\\])', rb"\1", value[1:-1])
        if not re.fullmatch(rb"[ -~]{1,512}", value):
            skipped += 1
            continue
        wire = value.decode("ascii")
        if wire.upper() == "INBOX":
            wire = "INBOX"
        alias = next((k for k, v in FOLDERS.items() if v == wire), None)
        key = alias or "f_" + hashlib.blake2s(value, key=salt, digest_size=16).hexdigest()
        parsed[key] = wire
    return (
        dict(
            sorted(parsed.items(), key=lambda kv: (kv[0] not in FOLDERS, kv[0] != "INBOX", kv[1]))
        ),
        skipped,
    )


def quote(wire):
    require(re.fullmatch(r"[ -~]{1,512}", wire))
    return '"' + wire.replace("\\", "\\\\").replace('"', '\\"') + '"'


def lookup(conn, args, start, end, upper, day):
    criteria = [f"{start}:{end}", "UID", f"1:{upper}"]
    if args.days:
        since = day - timedelta(days=min(args.days, day.toordinal()) - 1)
        criteria.extend(["SINCE", mail.stamp(since)])
    if args.query:
        conn.literal = args.query.encode("utf-8")
        criteria = ["CHARSET", "UTF-8", *criteria, args.field.upper()]
    else:
        criteria.append("ALL")
    results = mail.search_ids(conn, *criteria)
    require(len(results) <= end - start + 1 and all(n <= upper for n in results))
    return results


def remember(store, record, max_count):
    now = time.monotonic()
    for key in list(store):
        if store[key][-1] <= now:
            del store[key]
    while len(store) >= max_count:
        del store[next(iter(store))]
    key = secrets.token_hex(24)
    store[key] = (*record, now + 600)
    return key


def search(box, user, request):
    now = time.monotonic()
    if request.cursor:
        owner, args, folders, position, day, until = box.pages[request.cursor]
        require(owner == user and now < until)
    else:
        args = request
        day = mail.today()
        if args.folder == "INBOX":
            folders = [("INBOX", "INBOX")]
        elif args.folder in ("Sent", "Inviata"):
            # Keep the original localized alias for clients with a cached catalog.
            mapping, _ = box.discover()
            if "Sent" in mapping:
                folders = [("Sent", mapping["Sent"])]
            else:
                folders = [
                    (key, wire)
                    for key, wire in mapping.items()
                    if display(wire).split("/")[-1].casefold()
                    in {"sent messages", "sent items", "sent mail", "posta inviata", "inviata"}
                ]
                require(len(folders) == 1)
        else:
            mapping, skipped = box.discover()
            folders = (
                list(mapping.items())
                if args.folder == "all"
                else [(args.folder, mapping[args.folder])]
            )
            if args.folder == "all" and skipped:
                raise ValueError()
        position = None
    require(folders)
    key, wire = folders[0]
    rows = []
    more = False
    cap = min(PAGE, args.limit)
    with box.session(wire) as (conn, validity, count):
        high, upper = count, 4294967295
        if position:
            prior, seq, upper = position
            require(prior == validity)
            high = min(count, seq)
        for _ in range(4):
            if not high or not upper:
                break
            low = max(1, high - WINDOW + 1)
            ids = lookup(conn, args, low, high, upper, day)
            for n in ids:
                if len(rows) >= cap:
                    more = True
                    break
                raw = mail.peek(
                    conn, n, "HEADER.FIELDS (DATE FROM TO CC SUBJECT)", mail.HEADER_LIMIT
                )
                partial = not raw.endswith(b"\r\n\r\n")
                msg = BytesHeaderParser(policy=policy.default).parsebytes(raw)
                handle = remember(box.handles, (user, wire, validity, n), 1000)
                rows.append(
                    dict(
                        id=handle,
                        headers_partial=partial,
                        **{
                            k: mail.clean(str(msg.get(k, "")), 256)
                            for k in ("date", "from", "to", "cc", "subject")
                        },
                    )
                )
                upper = n - 1
            if more:
                break
            high = low - 1
            if len(rows) >= cap:
                break
    if high and upper:
        position = (validity, high, upper)
    else:
        folders = folders[1:]
        position = None
    result = dict(
        untrusted_mail=True, folder=display(wire), folder_id=key, matches=rows, more=bool(folders)
    )
    if folders:
        result["next_cursor"] = remember(box.pages, (user, args, folders, position, day), 64)
    return result
