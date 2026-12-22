"""Reject unexpected tracked assets. Report filenames, never matching data."""
import hashlib
import re
import subprocess
import sys
import zlib
from pathlib import Path

ALLOWED = {".go", ".swift", ".plist", ".mod", ".sum", ".py", ".md", ".yml", ".sh"}
SPECIAL = {
    ".gitignore", ".gitattributes", "LICENSE", "Scripts/requirements-build.txt", "Scripts/requirements-media.txt",
    "docs/images/icon.png", "docs/images/home.png", "docs/images/home-dark.png",
    "docs/images/menu.png", "docs/images/find.png",
}
BANNED = [
    rb"/(?:Users|home)/[^/\s]+/", rb"(?i)\bsk-(?:proj-)?[a-z0-9_-]{30,}",
    rb"(?i)\btunnel_[a-f0-9]{32}\b", rb"\bgh[pousr]_[a-zA-Z0-9]{30,}",
    rb"-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----", rb"(?i)https?://[^/\s]+:[^/\s]+@",
    rb"(?i)\b(?:authorization:\s*bearer|x-api-key:)\s+[a-z0-9_.-]{16,}",
]


def clean_png(data):
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        return False
    pos = 8
    while pos + 12 <= len(data):
        size = int.from_bytes(data[pos:pos + 4], "big")
        kind = data[pos + 4:pos + 8]
        end = pos + 8 + size
        if kind not in {b"IHDR", b"IDAT", b"IEND", b"sRGB", b"gAMA", b"cHRM", b"pHYs"}:
            return False
        if zlib.crc32(data[pos + 4:end]) != int.from_bytes(data[end:end + 4], "big"):
            return False
        pos = end + 4
        if kind == b"IEND":
            return pos == len(data)
    return False


def safe(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 2_000_000:
        return False
    if path.as_posix() == "Design/Convallaria.svg":
        # Pin the reviewed wordmark. Other SVG files are not allowed.
        return hashlib.sha256(path.read_bytes()).hexdigest() == "b4fb9cb1f35ede8fae204b2427510bcfd05ce74b5eb233aea1189bc154b09146"
    if path.as_posix() not in SPECIAL and path.suffix not in ALLOWED:
        return False
    data = path.read_bytes()
    if path.suffix == ".png":
        return clean_png(data)
    try:
        data.decode("utf-8")
    except UnicodeDecodeError:
        return False
    return b"\x00" not in data and not any(re.search(rule, data) for rule in BANNED)


if __name__ == "__main__":
    tracked = subprocess.check_output(["git", "ls-files", "-z"]).decode().split("\0")[:-1]
    bad = [name for name in tracked if not safe(Path(name))]
    if not tracked or bad:
        sys.exit(f"Review tracked files before publishing: {bad}")
    print(f"Checked {len(tracked)} source and documentation files.")
