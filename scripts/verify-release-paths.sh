#!/bin/bash
# Check the actual release files without printing any private paths in build logs.
set -euo pipefail
[[ $# -eq 1 && -e "$1" ]] || exit 2
python3 - "$1" <<'PY'
from pathlib import Path, PurePosixPath
import stat
import sys
import tarfile
import zipfile

root = Path(sys.argv[1])
paths = [b"/Users/", b"/private/var/folders/", b"/var/folders/", b"/home/runner/work/",
         str(Path.cwd().resolve()).encode()]
def check(data):
    if any(path in data or path.decode().encode("utf-16le") in data for path in paths):
        sys.exit("Release contains a local build path.")

def check_name(name):
    path = PurePosixPath(name)
    if path.is_absolute() or ".." in path.parts or "\\" in name:
        sys.exit("Unexpected archive member path.")
    check(name.encode())

if root.is_symlink():
    sys.exit("Expected a release file or directory, not a symlink.")

if root.suffix == ".zip":
    with zipfile.ZipFile(root) as archive:
        for item in archive.infolist():
            check_name(item.filename)
            if stat.S_ISLNK(item.external_attr >> 16):
                sys.exit("Unexpected symlink inside ZIP.")
            check(archive.read(item))
    sys.exit(0)

if root.name.endswith((".tar.gz", ".tgz")):
    with tarfile.open(root, "r:gz") as archive:
        for item in archive:
            check_name(item.name)
            if item.isdir():
                continue
            if not item.isfile():
                sys.exit("Unexpected non-file inside tarball.")
            with archive.extractfile(item) as stream:
                check(stream.read())
    sys.exit(0)

for file in root.rglob("*") if root.is_dir() else [root]:
    if file.is_symlink():
        sys.exit("Unexpected symlink inside release payload.")
    if not file.is_file():
        continue
    check(file.read_bytes())
PY
