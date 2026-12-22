"""Private paths shared with the native Dot Connect application."""

from pathlib import Path
import sys

VERSION = "0.9.1"


def archive_path():
    return Path.home() / "Library/Application Support/DotConnectOSS/WhatsApp/messages.db"


def attachment_helper():
    # The packaged gateway is Contents/Resources/DotMCP/DotMCP. Never search
    # a developer's PATH or the source tree for an executable.
    if not getattr(sys, "frozen", False):
        raise RuntimeError("PDF extraction requires the packaged helper")
    return Path(sys.executable).resolve().parents[2] / "Helpers" / "AttachmentText"
