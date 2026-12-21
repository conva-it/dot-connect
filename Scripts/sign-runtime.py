"""Sign nested runtime code from the inside out. Never sign symlinks."""
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1])
identity = sys.argv[2]
stamp = "--timestamp=none" if identity == "-" else "--timestamp"


def sign(path):
    options = [] if identity == "-" else ["--options", "runtime"]
    subprocess.run(["codesign", "--force", *options, stamp, "--sign",
                    identity, str(path)], check=True, stdout=subprocess.DEVNULL,
                   stderr=subprocess.PIPE)
    subprocess.run(["codesign", "--verify", "--strict", str(path)], check=True)


# PyInstaller may use either a full Python.framework or shared libraries.
for path in sorted(root.rglob("*"), key=lambda item: -len(item.parts)):
    if path.is_symlink() or path == root / "DotMCP":
        continue
    if path.is_dir() and path.suffix == ".framework":
        sign(path)
    elif path.is_file():
        with path.open("rb") as stream:
            if stream.read(4).hex() in {"cffaedfe", "feedfacf", "cafebabe", "cafebabf"}:
                sign(path)
sign(root / "DotMCP")
