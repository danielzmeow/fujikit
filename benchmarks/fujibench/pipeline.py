"""Compare fixed estimators on unseen capture groups, then fit separate preview profiles."""

from collections import Counter, defaultdict
from dataclasses import dataclass
from importlib.metadata import version
import hashlib
import json
import os
from pathlib import Path
import platform
import re

import numpy as np
from PIL import Image
import rawpy

from . import discover, imaging
from .metrics import errors, masked_samples
from .curves import fit_curves
from .model import Profile, fit
from .report import write_report


@dataclass
class Pair:
    group: str
    x: np.ndarray
    y: np.ndarray
    coverage: float
    qc: dict
    images: tuple | None = None
    alternate: np.ndarray | None = None


def _write(path, content):
    with open(path, "xb", opener=lambda p, f: os.open(p, f, 0o600)) as out:
        out.write(content)


def save(path, value):
    data = json.dumps(value, indent=2, sort_keys=True, allow_nan=False) + "\n"
    _write(path, data.encode("utf-8"))


def _components(keys, landmarks):
    """Merge time groups transitively across looks using only RAW thumbnails and landmarks."""
    parent = {group: group for group, _ in keys}

    def root(g):
        while parent[g] != g:
            parent[g] = parent[parent[g]]
            g = parent[g]
        return g

    for index, (group, key) in enumerate(keys):
        for j, (other, previous) in enumerate(keys[:index]):
            a, b = root(group), root(other)
            if a == b:
                continue
            if ((key ^ previous).bit_count() <= 6
                    or imaging.overlaps(landmarks[index], landmarks[j])
                    or imaging.overlaps(landmarks[j], landmarks[index])):
                parent[max(a, b)] = min(a, b)
    return {g: root(g) for g in parent}


def _pair(group, a, b, qc, report, alternate=None):
    x, y, mask = masked_samples(a, b)
    coverage = float(mask.mean()) if mask.size else 0.0
    if len(x) < 32 or coverage < 0.01:
        raise ValueError("Insufficient flat, unclipped area")
    if alternate is None:
        return Pair(group, x, y, coverage, qc, (a, b) if report else None)
    # The alternate never participates in selecting features, patches or folds.
    return Pair(group, x, y, coverage, qc, (a, b, alternate) if report else None,
                _blocks(alternate)[mask.ravel()])


def _inputs(rows, report, second_decode=None):
    data = defaultdict(list)
    rejected = defaultdict(Counter)
    info = {}
    keys, landmarks = [], []
    capture = None
    # Consecutive looks share a single decode. No decoded files on disk.
    for row in sorted(rows, key=lambda r: (r["capture"], r["look"])):
        slug = row["look"]
        if not re.fullmatch(r"[a-z0-9-]{1,100}", slug):
            raise ValueError("Invalid look")
        meta = {k: row[k] for k in ("model", "firmware", "settings", "mono")}
        if info.setdefault(slug, meta) != meta:
            raise ValueError("Split different settings, bodies and firmware into separate runs")
        if row["capture"] != capture:
            capture = row["capture"]
            raw = imaging.decode(Path(row["raw"]))
            keys.append((row["group"], imaging.duplicate_key(raw)))
            landmarks.append(imaging.landmarks(raw))
            source = imaging.frame(raw, row["zoom"])
            alternate = None
            if second_decode is not None:
                rgb = second_decode(Path(row["raw"]))
                if (rgb.shape != raw.shape or rgb.dtype.kind != "f"
                        or not (rgb.min() >= 0 and rgb.max() <= 1)):
                    raise ValueError("Incompatible alternate RAW decode")
                alternate = imaging.frame(rgb, row["zoom"])
        target = imaging.reference(Path(row["target"]))
        try:
            a, b, qc, other = imaging.align_inputs(source, target, alternate)
            qc["zoom"] = row["zoom"]
            data[slug].append(_pair(row["group"], a, b, qc, report, other))
        except ValueError as exc:
            rejected[slug][str(exc)] += 1
    merged = _components(keys, landmarks)
    for pairs in data.values():
        for p in pairs:
            p.group = merged[p.group]
    return data, info, rejected


def _training(pairs):
    """Equal initial weight per group and within it per frame."""
    n = min(2000, min(len(p.x) for p in pairs))
    def sample(p):
        idx = np.linspace(0, len(p.x)-1, n, dtype=int)
        return p.x[idx], p.y[idx]
    return tuple(np.concatenate(part) for part in zip(*(sample(p) for p in pairs)))


def _blocks(image):
    """All complete 8x8 blocks, including texture and clipping, on the same centered grid."""
    h, w = image.shape[:2]
    y, x = (h % 8) // 2, (w % 8) // 2
    a = image[y:y + h//8*8, x:x + w//8*8]
    return a.reshape(h//8, 8, w//8, 8, 3).mean((1, 3), dtype=np.float64).reshape(-1, 3)


def _score(pairs, mono, slug, group_ids, examples):
    groups = defaultdict(list)
    for pair in pairs:
        groups[pair.group].append(pair)
    if len(groups) < 3:
        raise ValueError("Need at least three capture groups")
    train = {g: _training(group) for g, group in groups.items()}
    scores = []
    for held in sorted(groups):
        other = [train[g] for g in sorted(train) if g != held]
        affine = fit(other, mono=mono, method="affine")
        curves = fit_curves(other, mono=mono)
        lut = fit(other, mono=mono)
        for p in groups[held]:
            results = dict(group=group_ids[held], coverage=p.coverage,
                           patches=len(p.x), geometry=p.qc)
            for name, pred in (("base", p.x), ("affine", affine.predict(p.x)),
                               ("curves", curves.predict(p.x)), ("lut", lut.predict(p.x))):
                results[name] = float(np.median(errors(pred, p.y, mono=mono)))
            scores.append(results)
            if p.images is not None:
                a, b = p.images
                prediction = lut.predict(a)
                full = errors(_blocks(prediction), _blocks(b), mono=mono)
                results["all_blocks"] = float(np.median(full))
                results["p90_blocks"] = float(np.percentile(full, 90))
                examples.append((slug, group_ids[held], a, prediction, b))
    metrics = ["base", "affine", "curves", "lut", "coverage"]
    if "all_blocks" in scores[0]:
        metrics.extend(["all_blocks", "p90_blocks"])
    stats = {m: float(np.median([s[m] for s in scores])) for m in metrics}
    stats.update(metric="|ΔL*|" if mono else "CIEDE2000",
                 p95=float(np.percentile([s["lut"] for s in scores], 95)),
                 pairs=len(scores), groups=len(groups), photos=scores,
                 wins_vs_affine=sum(s["lut"] < s["affine"] for s in scores),
                 wins_vs_curves=sum(s["lut"] < s["curves"] for s in scores),
                 wins_vs_base=sum(s["lut"] < s["base"] for s in scores))
    # A second view gives small groups as much influence as a large burst.
    stats["folds"] = []
    for group in sorted(groups):
        fold = [s for s in scores if s["group"] == group_ids[group]]
        stats["folds"].append(dict(group=group_ids[group], pairs=len(fold), **{
            m: float(np.median([s[m] for s in fold])) for m in metrics}))
    stats["group_median"] = {m: float(np.median([f[m] for f in stats["folds"]]))
                             for m in metrics}
    # Only now use the full dataset. This object never contributes to the scores.
    return stats, fit([train[g] for g in sorted(train)], mono=mono)


def _decoder():
    return dict(stage=imaging.DECODER, long_edge=imaging.LONG_EDGE,
                rawpy=version("rawpy"), libraw=list(rawpy.libraw_version),
                opencv=version("opencv-python-headless"))


def _inventory_id(rows):
    # One digest for the complete input set, independent of local path and ordering.
    ids = sorted((row["capture"], row["target_sha256"]) for row in rows)
    return hashlib.sha256(json.dumps(ids, separators=(",", ":")).encode()).hexdigest()


def _run(data, info, rejected, dest, report, *, synthetic, inventory_id=None):
    summary = {
        "format": "fujibench.summary.v1", "synthetic": synthetic,
        "decoder": None if synthetic else _decoder(),
        "python": platform.python_version(),
        "versions": {k: version(k) for k in ("numpy", "scipy", "scikit-image", "Pillow")},
        "looks": {}, "skipped": {},
    }
    examples, profiles = [], {}
    ids = sorted({p.group for pairs in data.values() for p in pairs})
    group_ids = {g: i for i, g in enumerate(ids, 1)}
    for slug in sorted(info):
        pairs = data.get(slug, [])
        counts = dict(rejected.get(slug, {}))
        groups = len({p.group for p in pairs})
        if groups < 3:
            summary["skipped"][slug] = dict(groups=groups, pairs=len(pairs), rejections=counts)
            continue
        meta = info[slug]
        stats, fitted = _score(pairs, discover.grayscale(meta), slug, group_ids, examples)
        stats.update(excluded=sum(counts.values()), rejections=counts, **meta)
        summary["looks"][slug] = stats
        profiles[slug] = fitted
    dest.mkdir(mode=0o700)
    save(dest / "summary.json", summary)
    for slug, profile in profiles.items():
        save(dest / f"{slug}.json", dict(format="fujibench.preview.v1", synthetic=synthetic,
             inventory_id=inventory_id, decoder=summary["decoder"], look=slug, **info[slug], profile=profile.to_dict()))
        _write(dest / f"{slug}.cube", profile.cube().encode("ascii"))
    if report:
        write_report(dest / "comparisons.html", summary, examples)
    if not profiles:
        raise ValueError("No look with three usable groups. See summary.json for exclusions")
    return summary


def evaluate(manifest: Path, dest: Path, report=False):
    rows = json.loads(manifest.read_text(encoding="utf-8"))["pairs"]
    discover.verify(rows)
    return _run(*_inputs(rows, report), dest, report, synthetic=False,
                inventory_id=_inventory_id(rows))


def demo(dest: Path, report=False):
    """A ground-truth mathematical transform on random swatches. No camera evidence."""
    rng = np.random.default_rng(4107)
    data, info = {}, {}
    for mono, slug in ((False, "synthetic-color"), (True, "synthetic-mono")):
        data[slug] = []
        info[slug] = dict(model="synthetic", firmware="none", settings={}, mono=mono)
        for i in range(4):
            rgb = rng.uniform(0.04, 0.96, (12, 18, 3))
            values = rgb @ np.array([0.38, 0.52, 0.1]) if mono else rgb
            output = 0.04 + 0.92 * (3 * values**2 - 2 * values**3)
            if mono:
                output = np.repeat(output[..., None], 3, axis=2)
            a, b = [v.repeat(16, 0).repeat(16, 1) for v in (rgb, output)]
            data[slug].append(_pair(str(i), a, b, {}, report))
    return _run(data, info, {}, dest, report, synthetic=True)


def _load(calibration):
    return _read_profile(json.loads(calibration.read_text(encoding="utf-8")))


def _read_profile(doc):
    from . import correction
    if isinstance(doc, dict) and doc.get("format") == correction.FORMAT:
        return correction.load(doc)
    if (not isinstance(doc, dict) or doc.get("format") != "fujibench.preview.v1"
            or doc.get("synthetic") is not False or doc["decoder"] != _decoder()):
        raise ValueError("Expected a camera profile from the same decoder and version")
    profile = Profile.from_dict(doc["profile"])
    if (profile.method != "lut" or (profile.mono is not doc["mono"] and profile.mono is not discover.grayscale(doc))
            or not re.fullmatch(r"[a-z0-9-]{1,100}", doc["look"])):
        raise ValueError("Inconsistent profile")
    return (doc["model"], doc["firmware"]), doc["look"], profile


def _render(source, profiles, *, include_original=False):
    from .correction import Correction
    from .preview import decode_camera
    model, firmware, zoom = discover.camera_info(source)
    if any(camera != (model, firmware) for camera, _, _ in profiles):
        raise ValueError("Camera or firmware differs from calibration")
    needs_rgb = any(isinstance(p, Correction) for _, _, p in profiles)
    needs_srgb = include_original or any(not isinstance(p, Correction) for _, _, p in profiles)
    srgb = imaging.frame(imaging.decode(source), zoom) if needs_srgb else None
    sensor = imaging.frame(decode_camera(source), zoom) if needs_rgb else None
    images = [p.predict(sensor if isinstance(p, Correction) else srgb) for _, _, p in profiles]
    return srgb, images


def preview(calibration: Path, source: Path, out: Path):
    """Transform a new RAF independently of any training files or camera JPEG."""
    if out.suffix.lower() not in (".jpg", ".jpeg"):
        raise ValueError("Preview output must be a new JPEG")
    profiles = [_load(calibration)]
    _, (image,) = _render(source, profiles)
    rgb = np.rint(image * 255).astype(np.uint8)
    with open(out, "xb", opener=lambda p, f: os.open(p, f, 0o600)) as stream:
        Image.fromarray(rgb).save(stream, "JPEG", quality=94, subsampling=0)


def sheet(calibrations, sources, out):
    """Render a local contact sheet, decoding each input space once per RAF."""
    from .report import write_sheet
    profiles = [_load(path) for path in calibrations]
    looks = [slug for _, slug, _ in profiles]
    if not looks or len(looks) != len(set(looks)) or not sources:
        raise ValueError("Supply distinct looks and at least one RAF")
    if out.suffix.lower() != ".html":
        raise ValueError("Sheet output must be a new .html file")

    def frames():
        for source in sources:
            yield _render(source, profiles, include_original=True)
    write_sheet(out, looks, frames())
