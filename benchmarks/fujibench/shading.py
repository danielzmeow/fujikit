"""Optional transfer test of one radial gain fitted on a pinned public exposure.

A scalar exposure shift in stops multiplies squared radius. The optical center
is approximated by the frame center. All sensor channels receive the same gain.
Only the donor contributes to the fit. This module never writes a profile.
"""
from collections import defaultdict
import json
from pathlib import Path

import numpy as np
from scipy.optimize import minimize_scalar
from skimage.color import rgb2lab

from . import discover, imaging
from .evaluate_looks import _camera, _embedded, _identify
from .metrics import errors
from .pipeline import _blocks, _decoder, _inputs, _inventory_id, save
from .preview import Catalog, DECODER
from .sensor import DONOR_SHA256


def _radius2(shape, zoom=1.0):
    """Approximate squared sensor radius, normalized to the uncropped corner."""
    h, w = shape[:2]
    if not np.isfinite(zoom) or zoom < 1:
        raise ValueError("Expected a finite digital zoom of at least 1")
    # align_inputs trims 4% on each side. Digital zoom is a centered crop.
    y, x = np.ogrid[:h, :w]
    distance2 = (x - (w - 1) / 2) ** 2 + (y - (h - 1) / 2) ** 2
    return distance2 * (.92 / zoom) ** 2 / ((w / 2) ** 2 + (h / 2) ** 2)


def _block_radii(r2):
    return _blocks(np.broadcast_to(r2[..., None], (*r2.shape, 3)))[:, 0]


def _gain(rgb, r2, ev):
    return np.clip(rgb * np.exp2(ev * r2[..., None]), 0, 1).astype(np.float32)


def _lightness(rgb):
    return rgb2lab(rgb.astype(np.float64, copy=False))[:, 0]


def _fit(linear, target, catalog):
    """Fit only on even checkerboard blocks and report odd blocks separately."""
    h, w = linear.shape[:2]
    positions = _block_radii(_radius2(linear.shape))
    rgb = _blocks(linear)
    reference = _lightness(_blocks(target))
    eligible = (reference > 15) & (reference < 90) & (rgb.max(axis=1) < .85)
    even = np.indices((h // 8, w // 8)).sum(axis=0).ravel() % 2 == 0
    train, held = eligible & even, eligible & ~even
    if not train.any() or not held.any():
        raise ValueError("Insufficient donor midtones for spatial validation")

    def residual(ev, mask):
        points = _gain(rgb[mask], positions[mask], ev)
        result = catalog.render(points[:, None, :], "provia")[:, 0, :]
        return _lightness(result) - reference[mask]

    def objective(ev):
        # Smooth absolute error with a 1.5 L* transition scale.
        return float(np.mean(np.hypot(residual(ev, train), 1.5)))

    optimum = minimize_scalar(objective, bounds=(0., 1.5), method="bounded",
                              options={"xatol": 1e-6})
    if not optimum.success or not np.isfinite(optimum.fun):
        raise ValueError("Could not estimate the public donor gain")
    ev = min((0., float(optimum.x), 1.5), key=objective)
    return dict(sample=7300, metric="|ΔL*|", gain_ev=ev,
                train_blocks=int(train.sum()), held_blocks=int(held.sum()),
                base=float(np.median(np.abs(residual(0., held)))),
                adjusted=float(np.median(np.abs(residual(ev, held)))))


def _control(donor, catalog):
    target = _embedded(donor)  # verifies the full donor hash before image decoding
    _, reference, qc, linear = imaging.align_inputs(imaging.decode(donor), target, _camera(donor))
    return dict(_fit(linear, reference, catalog), geometry=qc)


def _photo(pair, group, catalog, simulation, mono, ev):
    _, target, linear = pair.images
    radius = _radius2(linear.shape, pair.qc["zoom"])
    by_radius = np.argsort(_block_radii(radius), kind="stable")
    center, *_, edge = np.array_split(by_radius, 5)
    reference = _blocks(target)
    row = dict(group=group, blocks=len(reference))
    for key, rgb in (("base", linear), ("adjusted", _gain(linear, radius, ev))):
        prediction = _blocks(catalog.render(rgb, simulation))
        delta = errors(prediction, reference, mono=mono)
        row[key] = float(np.median(delta))
        row[key + "_edge"] = float(np.median(delta[edge]))
        row[key + "_center"] = float(np.median(delta[center]))
        row[key + "_p90"] = float(np.percentile(delta, 90))
    return row


def _medians(rows):
    return {k: float(np.median([row[k] for row in rows]))
            for k in rows[0] if k.startswith(("base", "adjusted"))}


def _summarize(photos):
    groups = defaultdict(list)
    for row in photos:
        groups[row["group"]].append(row)
    grouped = [dict(group=g, pairs=len(rows), **_medians(rows)) for g, rows in sorted(groups.items())]
    return dict(pairs=len(photos), groups=len(grouped), **_medians(photos),
                edge_wins=sum(r["adjusted_edge"] < r["base_edge"] for r in photos),
                edge_group_wins=sum(r["adjusted_edge"] < r["base_edge"] for r in grouped),
                group_median=_medians(grouped), by_group=grouped, photos=photos)


def run(donor: Path, inventory: Path, dest: Path) -> dict:
    """Freeze the donor-only gain before inspecting the transfer inventory."""
    catalog = Catalog.bundled()
    control = _control(donor, catalog)
    rows = json.loads(inventory.read_text(encoding="utf-8"))["pairs"]
    discover.verify(rows)
    if any(row["capture"] == DONOR_SHA256 for row in rows):
        raise ValueError("Keep the public donor out of the transfer inventory")
    data, info, rejected = _inputs(rows, True, second_decode=_camera)
    ids = {g: i + 1 for i, g in enumerate(sorted({p.group for ps in data.values() for p in ps}))}
    summary = dict(format="fujibench.shading.v1", decoder=_decoder(), camera_stage=DECODER,
                   catalog_sha256=catalog.digest, lattice_firmware="1.32",
                   inventory_id=_inventory_id(rows), control=control, looks={}, skipped={})
    for slug, meta in sorted(info.items()):
        pairs = data.get(slug, [])
        reasons = dict(rejected.get(slug, {}))
        try:
            labels = _identify(meta)
            if not pairs:
                raise ValueError("No usable pairs")
        except ValueError as exc:
            summary["skipped"][slug] = dict(reason=str(exc), pairs=len(pairs), rejections=reasons)
            continue
        photos = [_photo(p, ids[p.group], catalog, labels["simulation"], discover.grayscale(meta),
                         control["gain_ev"]) for p in pairs]
        summary["looks"][slug] = dict(**labels, **_summarize(photos), firmware=meta["firmware"],
                                      metric="|ΔL*|" if discover.grayscale(meta) else "CIEDE2000",
                                      excluded=sum(reasons.values()), rejections=reasons)
    dest.mkdir(mode=0o700)
    save(dest / "summary.json", summary)
    if not summary["looks"]:
        raise ValueError("No usable X100VI look. See summary.json for exclusions")
    return summary
