"""Paired experiment on the effect of using camera RGB as the LUT input."""

from collections import defaultdict
from dataclasses import replace
from html import escape
from importlib.metadata import version
import json
from pathlib import Path

import numpy as np

from . import discover, native
from .metrics import errors
from .model import fit
from .pipeline import _blocks, _decoder, _inputs, _training, save
from .report import _document, _preview


def _medians(rows):
    return {k: float(np.median([r[k] for r in rows]))
            for k in ("srgb", "camera", "difference", "srgb_all", "camera_all",
                      "srgb_p90", "camera_p90", "coverage")}


def _paired(pairs, mono, ids, examples=None):
    groups = defaultdict(list)
    for pair in pairs:
        if pair.alternate is None or pair.alternate.shape != pair.x.shape:
            raise ValueError("Missing or misaligned alternate samples")
        groups[pair.group].append(pair)
    if len(groups) < 3:
        raise ValueError("Need at least three usable capture groups")
    # Both fitters see identical sample indices, targets, priors and group weights.
    train = {g: (_training(ps), _training([replace(p, x=p.alternate) for p in ps]))
             for g, ps in groups.items()}
    photos, folds = [], []
    for held in sorted(groups):
        others = [train[g] for g in sorted(groups) if g != held]
        srgb, camera = (fit(list(part), mono=mono) for part in zip(*others))
        fold = []
        for pair in groups[held]:
            source, target, alternate = pair.images
            reference = _blocks(target)
            row = dict(group=ids[held], patches=len(pair.x), coverage=pair.coverage)
            previews = []
            for key, model, x, image in (("srgb", srgb, pair.x, source),
                                         ("camera", camera, pair.alternate, alternate)):
                values = errors(model.predict(x), pair.y, mono=mono)
                row[key] = float(np.median(values))
                prediction = model.predict(image)
                blocks = errors(_blocks(prediction), reference, mono=mono)
                row[key + "_all"] = float(np.median(blocks))
                row[key + "_p90"] = float(np.percentile(blocks, 90))
                if examples is not None:
                    previews.append(prediction)
            row["difference"] = row["camera"] - row["srgb"]
            if examples is not None:
                examples.append((row, *previews, target))
            fold.append(row)
        folds.append(dict(group=ids[held], pairs=len(fold), **_medians(fold)))
        photos.extend(fold)
    return dict(metric="|ΔL*|" if mono else "CIEDE2000", pairs=len(photos), groups=len(folds),
                photos=photos, folds=folds, **_medians(photos), group_median=_medians(folds),
                camera_wins=sum(r["difference"] < -1e-8 for r in photos),
                srgb_wins=sum(r["difference"] > 1e-8 for r in photos))


def _page(path, looks, examples):
    with _document(path, "Which input gets closer?", "PRIVATE · HELD-OUT CAMERA PAIRS") as out:
        out.write("""<p>Both previews use a fitted lookup table. Each excludes the entire group shown.
        Only the input color space changes. The reference at right was developed on the camera.</p>
        <p>Lower error is closer. The two flat scores are medians across photos of the median
        error on flat blocks. The other two scores include texture and clipped regions.
        The images are resized for comparison.</p></header>""")
        for i, (slug, stats) in enumerate(looks.items(), 1):
            out.write(f'<section id="look-{i}"><h2>{escape(slug)}</h2>'
                      f'<p>{stats["metric"]} · {stats["pairs"]} photos · {stats["groups"]} groups · '
                      f'{stats["excluded"]} excluded · {stats["coverage"]:.1%} flat coverage</p><dl>')
            for title, key in (("sRGB · flat", "srgb"), ("Camera RGB · flat", "camera"),
                               ("sRGB · all", "srgb_all"), ("Camera RGB · all", "camera_all")):
                out.write(f'<div><dt>{title}</dt><dd>{stats[key]:.2f}</dd></div>')
            out.write('</dl>')
            for row, srgb, cam, target in examples[slug]:
                out.write(f'<div class="row"><h3>Group {row["group"]}</h3>'
                          f'<a href="#look-{i}">Scores</a><a href="#top">Back to top</a>'
                          '</div><div class="photos">')
                out.write(_preview(srgb, f'sRGB input · {row["srgb"]:.2f}'))
                out.write(_preview(cam, f'Camera RGB input · {row["camera"]:.2f}'))
                out.write(_preview(target, 'Camera reference'))
                out.write('</div>')
            out.write('</section>')


def compare(manifest: Path, dest: Path, report=False):
    rows = json.loads(manifest.read_text(encoding="utf-8"))["pairs"]
    discover.verify(rows)
    data, info, rejected = _inputs(rows, True, second_decode=native.decode_native)
    groups = sorted({p.group for pairs in data.values() for p in pairs})
    ids = {g: i for i, g in enumerate(groups, 1)}
    summary = dict(format="fujibench.comparison.v1", decoder=_decoder(),
                   alternate_stage=native.DECODER, looks={}, skipped={},
                   versions={k: version(k) for k in ("numpy", "scipy", "scikit-image", "Pillow")})
    examples = defaultdict(list)
    for slug, meta in sorted(info.items()):
        pairs = data.get(slug, [])
        count = len({p.group for p in pairs})
        reasons = dict(rejected.get(slug, {}))
        if count < 3:
            summary["skipped"][slug] = dict(groups=count, pairs=len(pairs), rejections=reasons)
            continue
        stats = _paired(pairs, discover.grayscale(meta), ids, examples[slug] if report else None)
        stats.update(**meta, excluded=sum(reasons.values()), rejections=reasons)
        summary["looks"][slug] = stats
    dest.mkdir(mode=0o700)
    save(dest / "summary.json", summary)
    if not summary["looks"]:
        raise ValueError("No look with three usable groups. See summary.json")
    if report:
        _page(dest / "comparisons.html", summary["looks"], examples)
    return summary
