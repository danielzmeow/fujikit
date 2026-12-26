"""Validate a fixed X100VI lattice separately from fitting custom recipe corrections."""
from collections import defaultdict
from dataclasses import replace
import hashlib
from html import escape
from io import BytesIO
import json
from pathlib import Path

import cv2 as cv
import numpy as np
from PIL import Image, ImageOps
import rawpy

from . import discover, imaging
from .metrics import errors
from .model import fit
from .pipeline import _blocks, _decoder, _inputs, _inventory_id, _pair, _training, save
from .preview import Catalog, DECODER, decode_camera
from .sensor import DONOR_SHA256
from .report import _document, _preview


# Match ExifTool's printed FujiFilm tags, never a filename or a loose substring.
# FilmMode and Saturation are different tag namespaces, including for Acros.
_COLOR = {
    "F0/Standard (Provia)": "provia", "F1b/Studio Portrait Smooth Skin Tone (Astia)": "astia",
    "F2/Fujichrome (Velvia)": "velvia", "F4/Velvia": "velvia",
    "Pro Neg. Std": "pro-neg-std", "Pro Neg. Hi": "pro-neg-hi",
    "Classic Chrome": "classic-chrome", "Eterna": "eterna", "Classic Negative": "classic-neg",
    "Bleach Bypass": "eterna-bleach-bypass", "Nostalgic Neg": "nostalgic-neg",
    "Reala ACE": "reala-ace",
}
_MONO = {
    "None (B&W)": "monochrome", "B&W Red Filter": "monochrome-r",
    "B&W Yellow Filter": "monochrome-ye", "B&W Green Filter": "monochrome-g",
    "B&W Sepia": "sepia", "Acros": "acros", "Acros Red Filter": "acros-r",
    "Acros Yellow Filter": "acros-ye", "Acros Green Filter": "acros-g",
}
# Observable subset of the upstream neutral conversion. Even a full match
# cannot establish equal lighting, as-shot WB gains or spatial corrections.
_NEUTRAL = {
    "WhiteBalance": "Auto", "WhiteBalanceFineTune": "Red +0, Blue +0",
    "DevelopmentDynamicRange": 100, "HighlightTone": "0 (normal)", "ShadowTone": "0 (normal)",
    "Sharpness": "-4 (softest)", "NoiseReduction": "0 (normal)", "Clarity": 0,
    "GrainEffectRoughness": "Off", "ColorChromeEffect": "Off", "ColorChromeFXBlue": "Off",
}


def _identify(info):
    settings = info["settings"]
    if info["model"] != "X100VI" or settings.get("ColorSpace") != "sRGB":
        raise ValueError("Requires X100VI and explicit sRGB")
    mono = info["mono"]
    name = settings.get("Saturation") if mono else settings.get("FilmMode")
    simulation = (_MONO if mono else _COLOR).get(name)
    if (not simulation or (mono and settings.get("FilmMode"))
            or (not mono and settings.get("Saturation") in _MONO)):
        raise ValueError("Unrecognized or conflicting film simulation tags")
    reference = dict(_NEUTRAL)
    if mono:
        reference.update(BWAdjustment=0, BWMagentaGreen=0)
    else:
        reference["Saturation"] = "0 (normal)"
    missing = sorted(reference.keys() - settings.keys())
    different = [k for k, v in reference.items() if k in settings and settings[k] != v]
    if settings.get("DRangePriority", "Off") != "Off":
        different.append("DRangePriority")
    return dict(simulation=simulation, differences=sorted(different), missing=missing,
                status="recipe-mismatch" if different else
                       "incomplete-tags" if missing else "recorded-settings-match")


def _camera(path):
    return decode_camera(path, long_edge=imaging.LONG_EDGE)


def _score(row, name, point, image, target, blocks, mono):
    flat = errors(point, target, mono=mono)
    all_errors = errors(_blocks(image), blocks, mono=mono)
    row[name] = float(np.median(flat))
    row[name + "_all"] = float(np.median(all_errors))
    row[name + "_p90"] = float(np.percentile(all_errors, 90))


def _points(pair, catalog, simulation):
    if pair.alternate is None or pair.alternate.shape != pair.x.shape:
        raise ValueError("Missing paired linear RGB samples")
    return catalog.render(pair.alternate.astype(np.float32)[:, None, :], simulation)[:, 0, :]


def _medians(rows):
    keys = [key + suffix for key in ("base", "measured", "adjusted")
            for suffix in ("", "_all", "_p90")]
    return {k: float(np.median([r[k] for r in rows])) for k in keys + ["coverage"]}


def _compare(pairs, catalog, simulation, mono, ids, examples=None):
    groups = defaultdict(list)
    for pair in pairs:
        fixed = _points(pair, catalog, simulation)
        groups[pair.group].append((pair, replace(pair, x=fixed)))
    if len(groups) < 3:
        raise ValueError("Need three or more usable capture groups")
    # Equal group weighting, identical samples and targets, separate train
    # matrices for the two estimators. Neither sees the held group.
    training = {g: tuple(_training(part) for part in zip(*group)) for g, group in groups.items()}
    photos, folds = [], []
    for held in sorted(groups):
        others = [training[g] for g in sorted(groups) if g != held]
        base, adjusted = [fit(list(part), mono=mono) for part in zip(*others)]
        fold = []
        for pair, fixed in groups[held]:
            source, target, linear = pair.images
            reference = _blocks(target)
            rendered = catalog.render(linear, simulation)
            row = dict(group=ids[held], coverage=pair.coverage, patches=len(pair.x), geometry=pair.qc)
            previous = base.predict(source)
            corrected = adjusted.predict(rendered)
            _score(row, "base", base.predict(pair.x), previous, pair.y, reference, mono)
            _score(row, "measured", fixed.x, rendered, pair.y, reference, mono)
            _score(row, "adjusted", adjusted.predict(fixed.x), corrected, pair.y, reference, mono)
            if examples is not None:
                examples.append(_preview(previous, "Learned from sRGB") +
                                _preview(rendered, "Measured simulation") +
                                _preview(corrected, "Measured + correction") +
                                _preview(target, "Camera JPEG"))
            fold.append(row)
        photos.extend(fold)
        folds.append(dict(group=ids[held], pairs=len(fold), **_medians(fold)))
    return dict(metric="|ΔL*|" if mono else "CIEDE2000", pairs=len(photos), groups=len(folds),
                photos=photos, folds=folds, **_medians(photos), group_median=_medians(folds),
                adjusted_wins=sum(row["adjusted"] < row["base"] - 1e-8 for row in photos))


def _report(path, summary, examples):
    with _document(path, "X100VI · Held-out comparisons", "PRIVATE · OFFLINE PREVIEWS") as out:
        out.write("<p>Each row shows a scene excluded from both learned models. "
                  "Compare the third image with the camera JPEG on the right. "
                  "The neutral simulation alone omits custom adjustments. "
                  "Scores cover flat, unclipped patches. Lower is closer.</p></header>")
        for slug, stats in summary["looks"].items():
            out.write(f'<section><h2>{escape(slug)}</h2><p>{stats["groups"]} groups · '
                      f'{stats["pairs"]} usable · {stats["excluded"]} excluded · '
                      f'{escape(stats["status"])}</p><dl>')
            for k, name in (("base", "Learned"), ("measured", "Measured"), ("adjusted", "Corrected")):
                out.write(f'<div><dt>{name} · {escape(stats["metric"])}</dt><dd>{stats[k]:.2f}</dd></div>')
            out.write("</dl>")
            for i, (photo, html) in enumerate(zip(stats["photos"], examples[slug], strict=True), 1):
                out.write(f'<div class="row"><h3>Frame {i} · group {photo["group"]}</h3>'
                          f'<span>{photo["base"]:.2f} / {photo["measured"]:.2f} / '
                          f'{photo["adjusted"]:.2f} · coverage {photo["coverage"]:.1%}</span></div>'
                          f'<div class="photos sheet" style="grid-template-columns:repeat(auto-fit,minmax(min(17rem,100%),1fr))">{html}</div>')
            out.write("</section>")


def evaluate(inventory: Path, dest: Path, *, fit_profiles=False, report=False) -> dict:
    """Compare a learned sRGB LUT, a fixed lattice and its learned correction."""
    rows = json.loads(inventory.read_text(encoding="utf-8"))["pairs"]
    discover.verify(rows)
    data, info, rejected = _inputs(rows, True, second_decode=_camera)
    ids = {g: i + 1 for i, g in enumerate(sorted({p.group for ps in data.values() for p in ps}))}
    catalog = Catalog.bundled()
    examples = defaultdict(list)
    summary = dict(format="fujibench.evaluate-looks.v1", decoder=_decoder(),
                   camera_stage=DECODER, catalog_sha256=catalog.digest,
                   inventory_id=_inventory_id(rows), lattice_firmware="1.32", looks={}, skipped={})
    for slug, meta in sorted(info.items()):
        pairs = data.get(slug, [])
        groups = len({p.group for p in pairs})
        reasons = dict(rejected.get(slug, {}))
        try:
            labels = _identify(meta)
            if groups < 3:
                raise ValueError("Fewer than three usable capture groups")
        except ValueError as exc:
            summary["skipped"][slug] = dict(reason=str(exc), pairs=len(pairs), groups=groups,
                                             rejections=reasons)
            continue
        stats = _compare(pairs, catalog, labels["simulation"], discover.grayscale(meta), ids,
                         examples[slug] if report else None)
        stats.update(**labels, **meta, excluded=sum(reasons.values()), rejections=reasons)
        summary["looks"][slug] = stats
    dest.mkdir(mode=0o700)
    if report and summary["looks"]:
        _report(dest / "comparisons.html", summary, examples)
    if fit_profiles:
        from .correction import freeze
        for slug, stats in summary["looks"].items():
            doc = freeze(data[slug], catalog, slug, info[slug], summary["inventory_id"])
            stats["correction"] = f"{slug}.correction.json"
            save(dest / stats["correction"], doc)
    save(dest / "summary.json", summary)
    if not summary["looks"]:
        raise ValueError("No supported look with three usable groups. See summary.json")
    return summary


def _embedded(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError("Expected the original public X100VI sample 7300")
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != DONOR_SHA256:
            raise ValueError("Control requires the unmodified public X100VI sample 7300")
    with rawpy.imread(str(path)) as raw:
        thumb = raw.extract_thumb()
    with Image.open(BytesIO(thumb.data)) as im:
        if im.format != "JPEG" or im.mode != "RGB" or im.size != (4416, 2944):
            raise ValueError("Unexpected camera preview")
        view = np.asarray(ImageOps.exif_transpose(im))
        size = imaging._size(view.shape, imaging.LONG_EDGE)
        return cv.resize(view, size, interpolation=cv.INTER_AREA).astype(np.float32) / 255


def control(donor: Path, dest: Path, *, gallery=False) -> dict:
    """One untouched Provia shot vs its embedded JPEG, with no training."""
    target = _embedded(donor)
    a, b, qc, linear = imaging.align_inputs(imaging.decode(donor), target, _camera(donor))
    pair = _pair("control", a, b, qc, False, linear)
    catalog = Catalog.bundled()
    reference = _blocks(b)
    summary = dict(format="fujibench.provia-control.v1", decoder=_decoder(),
                   camera_stage=DECODER, catalog_sha256=catalog.digest,
                   sample=7300, firmware="1.01", lattice_firmware="1.32", simulation="provia",
                   differences=["Sharpness", "LensModulationOptimizer"],
                   metric="CIEDE2000", coverage=pair.coverage, patches=len(pair.x), geometry=qc)
    _score(summary, "base", pair.x, a, pair.y, reference, False)
    _score(summary, "measured", _points(pair, catalog, "provia"),
           catalog.render(linear, "provia"), pair.y, reference, False)
    dest.mkdir(mode=0o700)
    if gallery:
        from .gallery import public_gallery
        public_gallery(dest, catalog, linear, b)
    save(dest / "summary.json", summary)
    return summary
