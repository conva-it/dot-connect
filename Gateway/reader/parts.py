"""Small, conservative BODYSTRUCTURE reader. Unsupported forms yield no text."""

import re

TOKEN = re.compile(rb'\(|\)|"(?:[^"\\\r\n]|\\.)*"|[a-zA-Z0-9._/+:-]+')
CHARSETS = {"utf-8", "us-ascii", "iso-8859-1", "windows-1252"}


def parse(data):
    stack = [[]]
    pos = 0
    while pos < len(data):
        if data[pos] == 32:
            pos += 1
            continue
        token = TOKEN.match(data, pos)
        if not token or len(stack) > 16:
            raise ValueError()
        pos = token.end()
        raw = token.group()
        if raw == b"(":
            stack.append([])
        elif raw == b")":
            node = stack.pop()
            stack[-1].append(node)
        else:
            stack[-1].append(raw.strip(b'"').decode("ascii").lower())
    if len(stack) != 1 or len(stack[0]) != 1:
        raise ValueError()
    return stack[0][0]


def inline(node, index):
    if len(node) <= index:
        # Without the disposition extension we cannot exclude an attachment.
        return False
    if node[index] == "nil":
        return True
    disposition = node[index]
    return disposition == ["inline", "nil"]


def choose(node, prefix):
    if isinstance(node[0], list):
        i = 0
        while isinstance(node[i], list):
            i += 1
        if not inline(node, i + 2):
            return None
        # Do not walk attached mail, related resources or later mixed siblings.
        if node[i] in ("mixed", "related"):
            return choose(node[0], prefix + "1.")
        if node[i] == "alternative":
            for j, child in enumerate(node[:i], 1):
                part = choose(child, prefix + str(j) + ".")
                if part:
                    return part
        return None
    if node[:2] != ["text", "plain"] or len(node) < 8 or not inline(node, 9):
        return None
    params = [] if node[2] == "nil" else node[2]
    if not isinstance(params, list) or len(params) % 2:
        return None
    if any(k not in ("charset", "format", "delsp") for k in params[::2]):
        return None
    charset = dict(zip(params[::2], params[1::2])).get("charset", "us-ascii")
    if charset not in CHARSETS or node[5] not in ("7bit", "8bit", "quoted-printable", "base64"):
        return None
    size = int(node[6])
    if size < 0:
        return None
    return prefix.rstrip(".") or "1", node[5], charset, size


def plain_part(response):
    match = re.fullmatch(rb"BODYSTRUCTURE (\(.*\))", response, re.I)
    if match:
        try:
            return choose(parse(match[1]), "")
        except (ValueError, TypeError, IndexError):
            pass
    return None
