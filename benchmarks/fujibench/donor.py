"""Read-only count of possible X100VI donor RAFs. No pixel or camera access."""
import json
from pathlib import Path
import subprocess

from .discover import _files


# ExifTool FujiFilm.pm, RAF header offset 0x6c and MakerNotes tag 0x1436.
# IFD1:Compression describes the embedded thumbnail, not the raw data.
_COMPRESSION = {0: "uncompressed", 2: "lossless", 3: "lossy"}
_EXPECTED = {"File:FileType": "RAF", "IFD0:Make": "FUJIFILM", "IFD0:Model": "X100VI"}
_TAGS = (*_EXPECTED, "FujiFilm:ImageGeneration", "RAF:RAFCompression",
         "ExifTool:Warning", "ExifTool:Error")


def _category(tags):
    if "ExifTool:Error" in tags or "ExifTool:Warning" in tags:
        return "unknown"
    if any(tags.get(k) and tags[k] != v for k, v in _EXPECTED.items()):
        return "other"
    generation = tags.get("FujiFilm:ImageGeneration")
    if type(generation) is int and generation == 1:
        return "other"  # Re-developed from RAW
    if not all(tags.get(k) == v for k, v in _EXPECTED.items()):
        return "unknown"
    compression = tags.get("RAF:RAFCompression")
    if type(generation) is not int or generation != 0 or type(compression) is not int:
        return "unknown"
    return _COMPRESSION.get(compression, "unknown")


def _batch(paths):
    names = list(map(str, paths))  # Absolute paths from _files cannot be options.
    cmd = ["exiftool", "-config", "", "-q", "-q", "-j", "-G1", "-n",
           *("-" + tag for tag in _TAGS), *names]
    try:
        result = subprocess.run(cmd, capture_output=True, timeout=120)
        rows = json.loads(result.stdout)
    except FileNotFoundError:
        raise RuntimeError("Install ExifTool and make sure exiftool is on PATH.") from None
    except subprocess.TimeoutExpired:
        raise RuntimeError("ExifTool timed out. Check input files and try again.") from None
    except OSError:
        raise RuntimeError("Could not run ExifTool. Check installation and permissions.") from None
    except ValueError:
        raise RuntimeError("Could not read ExifTool metadata.") from None
    if (not isinstance(rows, list) or not all(isinstance(r, dict) for r in rows)
            or [r.get("SourceFile") for r in rows] != names):
        raise RuntimeError("Incomplete or reordered ExifTool response.")
    # A per-file error yields exit 1 even if all other files were read.
    if result.returncode and not (result.returncode == 1 and any("ExifTool:Error" in r for r in rows)):
        raise RuntimeError("ExifTool could not inspect all inputs.")
    return rows


def inspect_folder(root: Path) -> dict:
    """Count visible regular .raf files recursively, including repeated copies.

    Only original X100VI files with explicit compression metadata enter the
    three compression counts. Other cameras, formats and re-developments go
    in 'other'. Missing, unsupported or suspect metadata goes in 'unknown'.
    'uncompressed' is a candidate count only. No payload integrity, firmware
    compatibility or acceptance by a camera is established.
    """
    try:
        paths = _files([root], {".raf"})
    except (OSError, RuntimeError):
        raise ValueError("Expected an accessible RAF directory.") from None
    counts = dict(files=len(paths), uncompressed=0, lossless=0, lossy=0, other=0, unknown=0)
    for start in range(0, len(paths), 64):
        for row in _batch(paths[start:start + 64]):
            counts[_category(row)] += 1
    return counts
