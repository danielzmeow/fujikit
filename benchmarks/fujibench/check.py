"""Score fixed profiles on new captures without calling any estimator."""

import json

import numpy as np

from . import discover
from .metrics import errors
from .pipeline import _blocks, _decoder, _inputs, _inventory_id, _read_profile, save


def _read(file):
    return json.loads(file.read_text(encoding="utf-8"))


def _select(training, fresh, profiles):
    original = _inventory_id(training)
    for k in ("capture", "target_sha256"):
        if {row[k] for row in training}.intersection(row[k] for row in fresh):
            raise ValueError("New inventory repeats a training capture or JPEG")
    models, keys = {}, {}
    for doc in profiles:
        _, slug, model = _read_profile(doc)
        if doc.get("inventory_id") != original or not training:
            raise ValueError("Profile requires its original training inventory")
        key = {k: doc[k] for k in ("model", "firmware", "settings", "mono")}
        if slug in models or key in keys.values():
            raise ValueError("Choose distinct profiles")
        models[slug], keys[slug] = model, key
    selected = []
    for row in fresh:
        for slug, key in keys.items():
            if all(row[k] == value for k, value in key.items()):
                selected.append(dict(row, look=slug))
                break
    if not models or len(selected) != len(fresh) or {r["look"] for r in selected} != set(models):
        raise ValueError("Supply matching profiles for every look, firmware and recipe in this check")
    return selected, models


def check_profiles(training, inventory, profiles, dest, report=False):
    fresh = _read(inventory)["pairs"]
    discover.verify(fresh)
    selected, models = _select(_read(training)["pairs"], fresh, [_read(f) for f in profiles])
    from .correction import Correction
    from .preview import decode_camera
    camera = any(isinstance(m, Correction) for m in models.values())
    data, info, rejected = (_inputs(selected, True, second_decode=decode_camera) if camera
                            else _inputs(selected, True))
    summary = {"format": "fujibench.check.v1", "decoder": _decoder(), "looks": {}, "skipped": {}}
    examples = []
    for slug, model in models.items():
        photos = []
        for pair in data.get(slug, []):
            a, b = pair.images[:2]
            corrected = isinstance(model, Correction)
            prediction = model.predict(pair.images[2] if corrected else a)
            point = errors(model.predict(pair.alternate if corrected else pair.x), pair.y, mono=model.mono)
            full = errors(_blocks(prediction), _blocks(b), mono=model.mono)
            photos.append(dict(
                coverage=pair.coverage, patches=len(pair.x), geometry=pair.qc,
                base=float(np.median(errors(pair.x, pair.y, mono=model.mono))),
                lut=float(np.median(point)), all_blocks=float(np.median(full)),
                p90_blocks=float(np.percentile(full, 90))))
            if report:
                examples.append((slug, 0, a, prediction, b))
        counts = dict(rejected.get(slug, {}))
        if not photos:
            summary["skipped"][slug] = counts
            continue
        medians = {k: float(np.median([r[k] for r in photos]))
                   for k in ("base", "lut", "all_blocks", "p90_blocks", "coverage")}
        summary["looks"][slug] = dict(
            **info[slug], **medians, estimator="corrected" if isinstance(model, Correction) else "srgb",
            pairs=len(photos), photos=photos, rejections=counts,
            excluded=sum(counts.values()), metric="|ΔL*|" if model.mono else "CIEDE2000",
            p95=float(np.percentile([r["lut"] for r in photos], 95)))
    dest.mkdir(mode=0o700)
    save(dest / "summary.json", summary)
    if summary["skipped"]:
        raise ValueError("Some profiles have no usable pairs. See summary.json for exclusions")
    if report:
        from .report import write_check
        write_check(dest / "comparisons.html", summary, examples)
    return summary
