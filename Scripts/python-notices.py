"""Bundle third party notices from the isolated, version-pinned build environment."""
from importlib.metadata import distributions
from pathlib import Path
import sys
import sysconfig

print("CPython",sys.version.split()[0])
print((Path(sysconfig.get_path("stdlib"))/"LICENSE.txt").read_text())
for dist in sorted(distributions(),key=lambda d:d.name.casefold()):
    print("\n",dist.name,dist.version)
    print("https://pypi.org/project/"+dist.name+"/"+dist.version+"/")
    for path in (dist.files or []):
        if path.name.casefold().startswith(("license","copying","notice","licence")):
            print(dist.locate_file(path).read_text(errors="replace"))
