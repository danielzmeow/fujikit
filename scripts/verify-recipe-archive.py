#!/usr/bin/env python3
"""Exercise the installed CLI without USB, including refusal to emit lossy output."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

binary = Path(sys.argv[1]).resolve(strict=True)
root = Path(__file__).resolve().parents[1]
sample = (root / "conformance/recipe-archive-v2/examples/white-priority.json").read_bytes()
doc = json.loads(sample)


def run(*args, data=sample, status=0):
    result = subprocess.run([str(binary), "recipe-archive", *args], input=data, capture_output=True,
                            timeout=10, cwd=work)
    assert result.returncode == status, (args, result.returncode)
    if status:
        assert result.stdout == b"" and result.stderr, args
    return result


with tempfile.TemporaryDirectory() as work:
    report = json.loads(run("check", "-", "--json").stdout)
    assert report["whiteBalance"] == "Auto White Priority" and report["dynamicRange"] == "Auto"
    assert {note["field"] for note in report["downgradeLosses"]} == set(doc["extras"])
    refused = run("unpack", "-", status=1)
    assert all(key.encode() in refused.stderr for key in doc["extras"])
    exported = run("unpack", "-", "--allow-loss")
    assert json.loads(exported.stdout) == doc["recipe"] and b"mono_mg" in exported.stderr
    packed = run("pack", "-", data=exported.stdout)
    assert json.loads(packed.stdout) == dict(doc, extras={})
    assert json.loads(run("unpack", "-", data=packed.stdout).stdout) == doc["recipe"]
    absent = doc["recipe"].copy()
    del absent["why"]
    changed = run("pack", "-", data=json.dumps(absent).encode())
    assert b"why" in changed.stderr and json.loads(changed.stdout)["recipe"]["why"] == ""
    for data in (sample, b"[]", b"{", b" " * 1048577):
        run("pack", "-", data=data, status=1)
    for args in (("unpack", "-", "--allow-loss", "--allow-loss"), ("check", "-", "--camera"),
                 ("from-slot", "-", "0"), ("from-photo", "-"), ("adapter", "--yes")):
        run(*args, status=2)
    run("from-slot", "-", "1", "--allow-loss", data=b'{"slots":[]}', status=1)
    run("from-photo", "missing.jpg", "--allow-loss", status=1)
    private = run("check", "-", data=sample.replace(b'"extras":', b'"PRIVATE":0,"extras":'), status=1)
    assert b"PRIVATE" not in private.stderr and not list(Path(work).iterdir())
print("Recipe CLI passed: stdin, loss diagnostics, strict downgrades, malformed files and option guards.")
