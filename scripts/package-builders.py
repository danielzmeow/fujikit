#!/usr/bin/env python3
"""Build two source-only, reproducible ZIPs from a specific git tree, never the working directory."""
import argparse
import hashlib
import io
from pathlib import Path
import stat
import subprocess
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

parser = argparse.ArgumentParser()
parser.add_argument("tree", help="git tag, commit or tree")
parser.add_argument("output", type=Path)
args = parser.parse_args()
tree = subprocess.check_output(["git", "rev-parse", "--verify", "--end-of-options", args.tree + "^{tree}"],
                               text=True).strip()
args.output.mkdir(exist_ok=True, parents=True)
# One prior sidecar must not leave three new assets mixed with the old set.
# Exclusive creation below also protects against races after preflight.
for name in ("StudioStarter", "RecipeStarter"):
    for suffix in (".zip", ".zip.sha256"):
        dest = args.output / (name + suffix)
        if dest.exists() or dest.is_symlink():
            parser.error(f"{dest.name} already exists. Choose a fresh staging directory.")
studio = "examples/StudioStarter/"
portable = "conformance/recipe-archive-v2/"
manifest = b'''// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioStarter",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "FujiKit"),
        .target(name: "FujiPreviewKit", path: "PreviewKit/Sources/FujiPreviewKit", resources: [.process("Resources")]),
        .executableTarget(name: "StudioStarter", dependencies: ["FujiKit", "FujiPreviewKit"]),
        .testTarget(name: "StudioStarterTests", dependencies: ["StudioStarter", "FujiKit", "FujiPreviewKit"]),
    ]
)
'''


def package(name, paths, extra):
    payload = subprocess.check_output(["git", "archive", "--format=zip", tree, "--", *paths])
    dest = args.output / (name + ".zip")
    files = {}
    with ZipFile(io.BytesIO(payload)) as archive:
        for info in archive.infolist():
            if info.is_dir():
                continue
            if stat.S_ISLNK(info.external_attr >> 16):
                raise ValueError("Unexpected link")
            key = info.filename.removeprefix(studio)
            files[key] = archive.read(info)
    files.update(extra)
    with ZipFile(dest, "x", compression=ZIP_DEFLATED) as output:
        for key, data in sorted(files.items()):
            if key == "README.md" and name == "StudioStarter":
                data = data.replace(b" --package-path examples/StudioStarter", b"").replace(
                    b"the repository root", b"this unzipped directory").replace(b"](../../", b"](https://github.com/maam00/fujikit/tree/main/")
            item = ZipInfo(name + "/" + key)
            item.external_attr = 0o100644 << 16
            output.writestr(item, data, compress_type=ZIP_DEFLATED)
    digest = hashlib.sha256(dest.read_bytes()).hexdigest()
    with dest.with_suffix(".zip.sha256").open("x") as stream:
        stream.write(digest + "  " + dest.name + "\n")
    print(name, digest)


package("StudioStarter", [studio, "Sources/FujiKit", "PreviewKit/Sources/FujiPreviewKit", "LICENSE",
                          "THIRD_PARTY_NOTICES.md", "third_party"], {"Package.swift": manifest})
package("RecipeStarter", [portable, "conformance/recipe-v1", "site/recipes/exchange.js", "LICENSE",
                          *("benchmarks/fujibench/" + name + ".py" for name in ("__init__", "archive", "exchange"))],
        {"README.md": b"""# FujiKit portable recipe starter

Run these commands here with Node 22.18+ to check the examples and edit a recipe.

    node conformance/recipe-archive-v2/check.mjs --reference
    node conformance/recipe-archive-v2/example.mts

[Swift, TypeScript, Rust and Python instructions](conformance/recipe-archive-v2/README.md)
\nThe Swift CLI is a separate download. This kit contains source examples and tests for file interchange only.
"""})
