"""Match original X100VI RAFs to full-size camera re-developments, without decoding pixels.

Run fujibench discover --raw-dir RAW_DIR --jpeg-dir JPEG_DIR --out INVENTORY.json.
Keep the resulting file private because it contains absolute paths.
"""
from collections import Counter, defaultdict
from datetime import datetime, timedelta
import hashlib
import json
from pathlib import Path
import re
import subprocess


GROUP_GAP_SECONDS = 60
_MONO_PREFIXES = ("acros", "b&w", "monochrome", "sepia", "black & white")


# Group names matter: EXIF and Fujifilm can both supply e.g. Sharpness and WhiteBalance.
_SETTINGS = (
    "FilmMode", "Saturation", "WhiteBalance", "WhiteBalanceFineTune", "ColorTemperature",
    "DynamicRangeSetting", "DevelopmentDynamicRange", "DRangePriority",
    "HighlightTone", "ShadowTone", "Sharpness", "NoiseReduction", "Clarity",
    "GrainEffectRoughness", "GrainEffectSize", "ColorChromeEffect", "ColorChromeFXBlue",
    "BWAdjustment", "BWMagentaGreen",
)
# The serial is only an in-memory join constraint. Neither the ID nor times go into reports.
_IDENTITY = (
    "ExifIFD:SerialNumber", "ExifIFD:DateTimeOriginal", "ExifIFD:SubSecTimeOriginal",
    "FujiFilm:ImageCount", "ExifIFD:ExposureTime", "ExifIFD:FNumber", "ExifIFD:ISO",
    "IFD0:Orientation",
)
_TAGS = _IDENTITY + (
    "File:FileType", "IFD0:Model", "IFD0:Make", "IFD0:Software", "FujiFilm:ImageGeneration",
    "RAF:RawImageFullSize", "RAF:RawImageCroppedSize", "RAF:RawZoomSize", "RAF:RawZoomActive",
    "File:ImageWidth", "File:ImageHeight", "ExifIFD:ExifImageWidth",
    "ExifIFD:ExifImageHeight", "ExifIFD:ColorSpace",
) + tuple("FujiFilm:" + key for key in _SETTINGS)


def _files(roots, extensions):
    paths = set()
    for root in roots:
        root = root.resolve(strict=True)
        if not root.is_dir():
            raise NotADirectoryError("Expected an input directory")
        for path in root.rglob("*"):
            if (path.suffix.lower() in extensions and not path.is_symlink() and path.is_file()
                    and not any(part.startswith(".") for part in path.relative_to(root).parts)):
                paths.add(path)
    return sorted(paths)


def _metadata(paths):
    for start in range(0, len(paths), 64):
        batch = paths[start:start + 64]
        # No user config or arbitrary tags. File names are absolute, never ExifTool options.
        cmd = ["exiftool", "-config", "", "-q", "-q", "-j", "-G1", "-a",
               *("-" + tag for tag in _TAGS), *(str(p) for p in batch)]
        try:
            result = subprocess.run(cmd, capture_output=True, timeout=120)
        except FileNotFoundError:
            raise RuntimeError("Install ExifTool and make sure exiftool is on PATH.") from None
        except subprocess.TimeoutExpired:
            # TimeoutExpired includes the entire command, including every private path.
            raise RuntimeError("ExifTool timed out. Check the input files and try again.") from None
        except OSError:
            raise RuntimeError("Could not run ExifTool. Check its installation and permissions.") from None
        if result.returncode:
            raise RuntimeError("ExifTool could not inspect all inputs. Check for unreadable files.")
        records = json.loads(result.stdout)
        if [r.get("SourceFile") for r in records] != list(map(str, batch)):
            raise ValueError("Incomplete or reordered ExifTool response")
        yield from zip(batch, records)


def _sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _firmware(tags):
    firmware = re.fullmatch(r"Digital Camera X100VI Ver([0-9]+\.[0-9]+)", tags.get("IFD0:Software", ""))
    if not firmware or tags.get("IFD0:Make") != "FUJIFILM" or tags.get("IFD0:Model") != "X100VI":
        return None
    return firmware[1]


def _identity(tags):
    firmware = _firmware(tags)
    if not firmware:
        return None
    values = tuple(str(tags.get(k, "")).strip() for k in _IDENTITY)
    if any(tags.get(k) is None for k in _IDENTITY) or not all(values):
        return None
    try:
        when = datetime.strptime(f"{values[1]}.{values[2]}", "%Y:%m:%d %H:%M:%S.%f")
    except ValueError:
        return None
    return firmware, when, values


def _raw_info(tags):
    firmware = _firmware(tags)
    if (not firmware or tags.get("File:FileType") != "RAF"
            or tags.get("FujiFilm:ImageGeneration") != "Original Image"
            or not tags.get("RAF:RawImageFullSize")):
        raise ValueError("Expected an original X100VI RAF with camera metadata")
    zoom = 1.0
    if tags.get("RAF:RawZoomActive") == "Yes":
        def dimensions(key):
            match = re.fullmatch(r"([1-9]\d*)x([1-9]\d*)", str(tags.get(key, "")))
            if not match:
                raise ValueError("Missing or invalid active RAF zoom dimensions")
            return int(match[1]), int(match[2])

        width, height = dimensions("RAF:RawImageCroppedSize")
        zw, zh = dimensions("RAF:RawZoomSize")
        if width < zw or height < zh or width * zh != height * zw:
            raise ValueError("Inconsistent active RAF zoom dimensions")
        zoom = width / zw
    elif tags.get("RAF:RawZoomActive", "No") != "No":
        raise ValueError("Unrecognized RAF zoom status")
    return tags["IFD0:Model"], firmware, zoom


def camera_info(path: Path) -> tuple[str, str, float]:
    """Read model, firmware and active digital zoom from one original RAF."""
    if path.suffix.lower() != ".raf" or path.is_symlink() or not path.is_file():
        raise ValueError("Expected a regular RAF file")
    (_, tags), = _metadata([path.resolve(strict=True)])
    return _raw_info(tags)


def _groups(times):
    """Group adjacent exposures transitively. Only an opaque member ID leaves this function."""
    clusters = []
    previous = None
    for capture, when in sorted(times.items(), key=lambda item: item[1]):
        if previous is None or when - previous > timedelta(seconds=GROUP_GAP_SECONDS):
            clusters.append([])
        clusters[-1].append(capture)
        previous = when
    groups = {}
    for members in clusters:
        group = min(members)
        groups.update(dict.fromkeys(members, group))
    return groups


def grayscale(meta):
    """A monochrome film ID alone cannot establish a neutral grey output."""
    tags = meta["settings"]
    return (meta["mono"] is True and tags.get("Saturation") != "B&W Sepia"
            and tags.get("BWAdjustment", 0) == 0 and tags.get("BWMagentaGreen", 0) == 0)


def _render(tags):
    if (tags.get("File:FileType") != "JPEG"
            or tags.get("FujiFilm:ImageGeneration") != "Re-developed from RAW"
            or (tags.get("File:ImageWidth"), tags.get("File:ImageHeight")) != (7728, 5152)
            or (tags.get("ExifIFD:ExifImageWidth"), tags.get("ExifIFD:ExifImageHeight")) != (7728, 5152)):
        return None
    settings = {k: tags["FujiFilm:" + k] for k in _SETTINGS if "FujiFilm:" + k in tags}
    if "ExifIFD:ColorSpace" in tags:
        settings["ColorSpace"] = tags["ExifIFD:ColorSpace"]
    # Monochrome looks are often encoded as Saturation instead of FilmMode.
    film = settings.get("FilmMode") or settings.get("Saturation", "")
    mono = film == "None (B&W)" or str(film).lower().startswith(_MONO_PREFIXES)
    if "FilmMode" not in settings and not mono:
        return None
    slug = re.sub("[^a-z0-9]+", "-", str(film).lower()).strip("-")
    if not slug or slug.startswith("unknown") or not {"WhiteBalance", "ShadowTone", "HighlightTone"} <= settings.keys():
        return None
    return slug, settings, mono


def discover(raw_dir: Path, jpeg_dirs: list[Path]) -> dict:
    """Return a private deterministic inventory. Never infer matches from paths or sequence numbers alone."""
    raws = _files([raw_dir], {".raf"})
    jpegs = _files(jpeg_dirs, {".jpg", ".jpeg"})
    return _inventory(raws, jpegs)


def _inventory(raws, jpegs):
    counts = Counter(raw_files=len(raws), jpeg_files=len(jpegs))
    sources = defaultdict(dict)
    for path, tags in _metadata(raws):
        key = _identity(tags)
        try:
            _, _, zoom = _raw_info(tags)
        except ValueError:
            counts["excluded_raw"] += 1
            continue
        if not key:
            counts["excluded_raw"] += 1
            continue
        digest = _sha256(path)
        if digest in sources[key]:
            counts["duplicate_raw"] += 1
        sources[key].setdefault(digest, (path, zoom))

    groups = defaultdict(dict)
    variants = defaultdict(set)
    times = {}
    for path, tags in _metadata(jpegs):
        key = _identity(tags)
        render = _render(tags)
        if not key or not render:
            counts["excluded_jpeg"] += 1
            continue
        if key not in sources:
            counts["unmatched_jpeg"] += 1
            continue
        if len(sources[key]) != 1:
            counts["ambiguous_raw_matches"] += 1
            continue
        (capture, (raw, zoom)), = sources[key].items()
        slug, settings, mono = render
        times[capture] = key[1]
        signature = hashlib.sha256(json.dumps(settings, sort_keys=True).encode()).hexdigest()
        bucket = groups[capture, slug, signature]
        digest = _sha256(path)
        if digest in bucket:
            counts["duplicate_jpeg"] += 1
            continue
        bucket[digest] = dict(raw=str(raw), target=str(path), target_sha256=digest,
                              capture=capture, model="X100VI", zoom=zoom,
                              firmware=key[0], settings=settings, mono=mono)

    pairs = []
    for (_, slug, signature), bucket in groups.items():
        if len(bucket) == 1:
            variants[slug].add(signature)
    for (_, slug, signature), bucket in sorted(groups.items()):
        # A second, different output for identical recorded settings could be a re-encode.
        # Never promote it to a second independent training example or silently pick one.
        if len(bucket) != 1:
            counts["ambiguous_targets"] += len(bucket)
            continue
        item = next(iter(bucket.values()))
        item["look"] = slug if len(variants[slug]) == 1 else f"{slug}-{signature[:12]}"
        pairs.append(item)
    clusters = _groups({p["capture"]: times[p["capture"]] for p in pairs})
    for item in pairs:
        item["group"] = clusters[item["capture"]]
    counts.update(pairs=len(pairs), captures=len(clusters), groups=len(set(clusters.values())),
                  looks=len({p["look"] for p in pairs}))
    return {"pairs": pairs, "counts": dict(counts)}


def verify(rows: list[dict]) -> None:
    """Rebuild all rows from their local files before splitting by look or merging groups.

    This checks consistency of the supplied set. Use a trusted inventory or repeat discovery
    against the original directories to establish completeness.
    """
    if not isinstance(rows, list) or not rows:
        raise ValueError("A nonempty list of benchmark pairs is required")

    def checked_path(value, suffixes):
        if not isinstance(value, str):
            raise ValueError("Missing input path")
        path = Path(value)
        if (not path.is_absolute() or path.suffix.lower() not in suffixes or not path.is_file()
                or str(path.resolve()) != value):
            raise ValueError("Expected a canonical absolute path to a regular original file")
        return path

    raw_by_capture = {}
    targets, digests, keys = set(), set(), set()
    for row in rows:
        if not isinstance(row, dict) or not all(isinstance(row.get(k), str)
                                                for k in ("capture", "look", "target_sha256")):
            raise ValueError("Incomplete benchmark pair")
        raw = checked_path(row.get("raw"), {".raf"})
        target = checked_path(row.get("target"), {".jpg", ".jpeg"})
        key = row["capture"], row["look"]
        if target in targets or row["target_sha256"] in digests or key in keys:
            raise ValueError("Repeated target or capture/look pair")
        if raw_by_capture.setdefault(row["capture"], raw) != raw:
            raise ValueError("One capture references multiple RAF paths")
        targets.add(target)
        digests.add(row["target_sha256"])
        keys.add(key)

    expected = _inventory(sorted(set(raw_by_capture.values())), sorted(targets))["pairs"]
    # Canonical JSON compares types strictly (e.g. true vs 1) and treats row order as irrelevant.
    def canonical(items):
        return sorted(json.dumps(row, sort_keys=True, allow_nan=False) for row in items)

    if canonical(rows) != canonical(expected):
        raise ValueError("Inventory disagrees with file hashes, camera metadata or capture groups")
