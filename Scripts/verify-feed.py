"""Check the signed Sparkle feed against the build and the exact DMG on disk."""
from pathlib import Path
import plistlib
import subprocess
import sys
import xml.etree.ElementTree as ET

sparkle, channel, directory, source = map(Path, sys.argv[1:])
preview = str(channel) == "preview"
if str(channel) not in {"preview", "distribution"}:
    sys.exit("Unknown update channel")
account = "it.convallaria.dotconnect." + ("preview" if preview else "updates")
signer = [sparkle / "bin/sign_update", "--account", account, "--verify"]
info = plistlib.loads(source.read_bytes())
version = info["CFBundleShortVersionString"]
prefix = ("https://example.invalid/" if preview else
          f"https://github.com/conva-it/dot-connect/releases/download/v{version}/")
feed = directory / "appcast.xml"
disk = directory / f"Dot-Connect-{version}-arm64.dmg"


def verify(*args):
    result = subprocess.run([*signer, *args], capture_output=True)
    if result.returncode:
        sys.exit("Sparkle signature verification failed")


verify(feed)
ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
root = ET.parse(feed).getroot()
(channel_node,) = root.findall("channel")
(item,) = channel_node.findall("item")
(enclosure,) = item.findall("enclosure")
expected = {
    "version": info["CFBundleVersion"],
    "shortVersionString": version,
    "minimumSystemVersion": info["LSMinimumSystemVersion"],
    "hardwareRequirements": "arm64",
}
if (channel_node.findtext(ns + "bundleIdentifier") != info["CFBundleIdentifier"]
        or any(item.findtext(ns + key) != value for key, value in expected.items())
        or enclosure.get("url") != prefix + disk.name
        or enclosure.get("length") != str(disk.stat().st_size)):
    sys.exit("Unexpected appcast metadata")
verify(disk, enclosure.attrib[ns + "edSignature"])
print("Verified signed feed, update metadata and disk image")
