"""Build a local Pages candidate. Never publish, fetch or modify a Pages checkout."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MANIFESTS = ROOT / "Tests" / "RecipeSite"
SENSOR_SHA = "3239d4a147051231f908e8cdd4ec10b38104e1f6da0c24b303bbabbbfb386f53"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT)


def reviewed_assets():
    files = {"sensor.html": SENSOR_SHA}
    for name in ("looks", "demo"):
        files.update(json.loads((MANIFESTS / f"{name}-manifest.json").read_text()))
    return files


def stage(output, ref):
    if output.exists() or output.is_symlink():
        raise SystemExit("Choose a new output directory.")
    revision = git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()
    # Only copy tracked source and the explicitly reviewed assets. Never merge
    # an old deployment, an arbitrary checkout or a local photo directory.
    paths = git("ls-files", "-z", "--", "site/").decode().strip("\0").split("\0")
    entries = {}
    for name in paths:
        path = ROOT / name
        if path.is_symlink() or not path.is_file() or path.resolve() != path:
            raise SystemExit(f"Expected a regular site file: {name}")
        entries[str(path.relative_to(ROOT / "site"))] = path.read_bytes()
    for name, digest in reviewed_assets().items():
        data = git("show", f"{revision}:{name}")
        if sha256(data).hexdigest() != digest or name in entries:
            raise SystemExit(f"Review changed Pages asset before staging: {name}")
        entries[name] = data
    lab = ROOT / "browser/dist/FujiKit-Lab.html"
    if not lab.is_file() or lab.is_symlink():
        raise SystemExit("Run npm test in browser/ first.")
    entries["lab/index.html"] = lab.read_bytes()
    for name in ("index.html", "recipes/index.html", "recipes/exchange.js", "recipes/builder.js",
                 "lab/index.html", "darkroom.html", ".nojekyll"):
        if name not in entries:
            raise SystemExit(f"Missing {name}")
    with tempfile.TemporaryDirectory(dir=output.parent) as work:
        staged = Path(work) / "site"
        for name, data in entries.items():
            if Path(name).is_absolute() or ".." in Path(name).parts:
                raise SystemExit("Expected a relative website path.")
            dest = staged / name
            dest.parent.mkdir(exist_ok=True, parents=True)
            dest.write_bytes(data)
        subprocess.run(["scripts/verify-release-paths.sh", staged], cwd=ROOT, check=True)
        if output.exists() or output.is_symlink():
            raise SystemExit("Output changed while staging.")
        staged.rename(output)
    print(f"Staged {len(entries)} files with reviewed assets from {revision}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--assets", default="origin/gh-pages")
    args = parser.parse_args()
    stage(args.output.absolute(), args.assets)
