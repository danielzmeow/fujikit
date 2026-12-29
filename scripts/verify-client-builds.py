"""Opt-in Mac compatibility checks on reviewed, pinned, local client sources."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CASSINI = "f98b22bbf39b4a223a530da09d2ea8395fadb8ce"  # v0.4.0
KOMA = "932bc21ac0452ea8af92e8f7309495e28d13fc91"  # v1.0.0


def run(*args, **kw):
    print("+", *args, flush=True)
    subprocess.run(args, check=True, **kw)


def export(source, revision, target):
    target.mkdir()
    with tempfile.TemporaryFile() as archive:
        run("git", "-C", source, "archive", revision, stdout=archive)
        archive.seek(0)
        run("tar", "-xf", "-", "-C", target, stdin=archive)


def verify(args, work):
    # Work on immutable snapshots. Preserve user checkouts, existing locks and pins.
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    export(ROOT, revision, work / "fujikit")
    if args.cassini:
        app = work / "cassini"
        export(args.cassini, CASSINI, app)
        manifest = app / "Package.swift"
        source = manifest.read_text()
        old = '.package(url: "https://github.com/maam00/fujikit.git", exact: "0.9.0")'
        if source.count(old) != 1:
            raise SystemExit("Unexpected Cassini dependency")
        manifest.write_text(source.replace(old, '.package(path: "../fujikit")'))
        (app / "Package.resolved").unlink(missing_ok=True)
        temp = work / "tmp"
        temp.mkdir()
        run("swift", "test", cwd=app, env=dict(os.environ, TMPDIR=str(temp) + "/"))
    if args.koma:
        app = work / "koma"
        export(args.koma, KOMA, app)
        project = app / "Koma.xcodeproj"
        manifest = project / "project.pbxproj"
        source, n = re.subn(
            r'repositoryURL = "https://github\.com/maam00/fujikit\.git";\s*'
            r'requirement = \{\s*branch = main;\s*kind = branch;\s*\};',
            'relativePath = "../fujikit";', manifest.read_text()
        )
        if n != 1:
            raise SystemExit("Unexpected Koma dependency")
        manifest.write_text(source.replace("XCRemoteSwiftPackageReference", "XCLocalSwiftPackageReference"))
        (project / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved").unlink(missing_ok=True)
        builds = [("KomaMac", "generic/platform=macOS", "build"), ("Koma", "generic/platform=iOS", "build")]
        if args.simulator:
            builds.append(("Koma", "platform=iOS Simulator,id=" + args.simulator, "test"))
        else:
            builds.append(("Koma", "generic/platform=iOS Simulator", "build-for-testing"))
        for scheme, destination, action in builds:
            run("xcodebuild", "-project", project, "-scheme", scheme, "-destination", destination,
                "-derivedDataPath", work / "DerivedData", "-disableAutomaticPackageResolution",
                "-parallel-testing-enabled", "NO", "CODE_SIGNING_ALLOWED=NO", action, cwd=app)
    print("Client checks passed against", revision)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cassini", type=Path, help="local Cassini git repository with v0.4.0")
    parser.add_argument("--koma", type=Path, help="local Koma git repository with v1.0.0")
    parser.add_argument("--simulator", help="optional disposable iOS simulator UDID for Koma tests")
    args = parser.parse_args()
    if not (args.cassini or args.koma) or (args.simulator and not args.koma):
        parser.error("Specify --cassini or --koma. A simulator requires --koma.")
    if args.simulator and not re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", args.simulator):
        parser.error("Expected an iOS simulator UDID")
    with tempfile.TemporaryDirectory(prefix="fuji-client-builds-") as temp:
        verify(args, Path(temp))
