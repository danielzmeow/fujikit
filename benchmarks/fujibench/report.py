"""Private, standalone comparison sheet. Only selected scores and pixels leave memory."""

from base64 import b64encode
from collections.abc import Iterable
from contextlib import contextmanager
from html import escape
from io import BytesIO
import math
from numbers import Integral, Real
import os
from pathlib import Path
import re

import numpy as np
from PIL import Image


_HEAD = """<!doctype html>
<html lang="en"><head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title} · FujiKit</title>
<style>
* {box-sizing:border-box}
body {background:#f7f5ed;color:#20201c;margin:auto;width:min(91%,90rem);
      padding-block:clamp(1.4rem,5vw,4rem);font:100%/1.5 "Helvetica Neue",Arial,sans-serif}
h1,h2,h3,p,figure {margin:0}
h1,h2 {font:normal clamp(2.8rem,6vw,5.8rem)/1 Georgia,serif;
       letter-spacing:-.05em;overflow-wrap:anywhere}
h2 {font-size:clamp(2rem,4vw,3rem)}
h3 {font-size:1.1rem}
p {max-width:74ch;margin-top:1rem;color:#57574f}
strong {display:block;color:#ae381f;font-size:.8rem;letter-spacing:.095em;
        padding-bottom:.9rem;margin-bottom:1.5rem;border-bottom:1px solid #20201c}
a {color:#982e16;text-underline-offset:.2rem;overflow-wrap:anywhere}
a:hover {color:#20201c}
:focus-visible {outline:3px solid #ae381f;outline-offset:3px}
nav,.row {display:flex;align-items:baseline;flex-wrap:wrap;gap:.5rem 1rem;margin:1.5rem 0 1rem}
nav a {padding:.6rem 0}
.row a {font-size:.9rem}
.row h2,.row h3 {margin-right:auto}
section {border-top:1px solid #20201c;padding-top:1.5rem;margin-top:2rem}
dl,.photos {display:grid;gap:1.5rem 1rem}
dl {max-width:54rem;grid-auto-flow:column;grid-auto-columns:minmax(0,1fr);
    align-items:end;font-variant-numeric:tabular-nums}
dt,figcaption {font-size:.875rem;color:#57574f;margin-bottom:.45rem;overflow-wrap:anywhere}
dd {font-size:1.55rem;margin:0}
.photos {grid-template-columns:repeat(3,minmax(0,1fr))}
.sheet {grid-template-columns:repeat(auto-fit,minmax(min(21rem,100%),1fr))}
img {display:block;width:100%;height:auto}
@media(max-width:40rem) {
  dl {grid-auto-flow:row;grid-template-columns:1fr 1fr}
  .photos {grid-template-columns:1fr}
}
</style></head><body><main id="top">
<header><strong>{notice}</strong>
<h1>{title}</h1>
"""
_COMPARISON = """
<p>Compare models within each look. Lower error means a closer match.
The middle preview uses a lookup table (LUT) fitted without the group shown.</p>
"""
_CHECK = """
<p>We applied the saved lookup table (LUT) to additional camera pairs with no refit.
Lower error means a closer match. These scores describe only the pairs shown.
Similar scenes may appear in both the calibration and check sets.</p>
"""
_SCORES = """
<p>The score grid covers only flat, unclipped areas. Each photo contributes its median
patch error. We show the median across photos and the 95th percentile of those
photo medians for the LUT. Median coverage is the median share of blocks kept
per photo. The resized JPEG previews are for viewing only.</p></header>
"""


def _count(value):
    if not isinstance(value, Integral) or isinstance(value, bool) or value < 0:
        raise ValueError("Expected a non-negative count or group number")
    return int(value)


def _score(value):
    if (not isinstance(value, Real) or isinstance(value, bool)
            or not math.isfinite(value) or value < 0):
        raise ValueError("Expected a finite, non-negative score")
    return float(value)


def _heading(number, slug, stats, *, frozen):
    metric = stats["metric"]
    if (not re.fullmatch(r"[a-zA-Z0-9_-]{1,128}", slug)
            or not re.fullmatch(r"[a-zA-Z0-9 Δδ∆₀*_|()-]{1,48}", metric)):
        raise ValueError("Invalid look or metric label")
    pairs, excluded = (_count(stats[k]) for k in ("pairs", "excluded"))
    coverage = _score(stats["coverage"])
    if coverage > 1:
        raise ValueError("Coverage must be a fraction")
    scores = [("Decoded", "base")]
    groups = ""
    if not frozen:
        groups = f'{_count(stats["groups"])} groups · '
        scores.append(("Affine", "affine"))
        if "curves" in stats:
            scores.append(("Affine + tone curves", "curves"))
    scores.extend([("LUT", "lut"), ("LUT p95", "p95")])
    cells = "".join(f"<div><dt>{label}</dt><dd>{_score(stats[key]):.2f}</dd></div>"
                    for label, key in scores)
    extra = []
    for key, label in (("all_blocks", "photo median"), ("p90_blocks", "photo 90th percentile")):
        if key in stats:
            extra.append(f"{label} {_score(stats[key]):.2f}")
    line = ""
    if extra:
        line = ("<p>All-block stress check · Pixelwise LUT averaged over every aligned 8 × 8 block, including edges "
                "and clipping · median across photos · " + " · ".join(extra) + "</p>")
    return (f'<section id="look-{number}"><h2>{escape(slug)}</h2><p>{escape(metric)} · {pairs} pairs · '
            f"{groups}{excluded} excluded · {coverage:.1%} median coverage</p>"
            f"<dl>{cells}</dl>{line}\n")


def _preview(rgb, label):
    # Construct a fresh image from pixels. No EXIF, original filenames or ICC tags.
    rgb = np.asarray(rgb)
    label = escape(label)
    if (rgb.ndim != 3 or rgb.shape[-1] != 3 or not rgb.size or rgb.dtype.kind != "f"
            or not (rgb.min() >= 0 and rgb.max() <= 1)):
        raise ValueError("Expected finite RGB floats in [0, 1]")
    image = Image.fromarray(np.rint(rgb * 255).astype(np.uint8))
    image.thumbnail((520, 520), Image.Resampling.LANCZOS)
    buffer = BytesIO()
    # Keep full chroma. Pillow's optional optimisation pass can exhaust its
    # fixed-size memory buffer on a noisy 4:4:4 preview.
    image.save(buffer, format="JPEG", quality=82, subsampling=0)
    data = b64encode(buffer.getbuffer()).decode("ascii")
    return (f'<figure><figcaption>{label}</figcaption><img alt="{label}" loading="lazy" '
            f'width="{image.width}" height="{image.height}" '
            f'src="data:image/jpeg;base64,{data}"></figure>\n')


@contextmanager
def _document(dest, title, notice):
    # Stream one preview at a time and avoid following an existing path.
    out = open(dest, "x", encoding="utf-8", opener=lambda p, f: os.open(p, f, 0o600))
    try:
        with out:
            out.write(_HEAD.replace("{title}", title).replace("{notice}", notice))
            yield out
            out.write("</main></body></html>\n")
    except BaseException:
        dest.unlink(missing_ok=True)
        raise


def write_sheet(dest: Path, looks: list[str],
                frames: Iterable[tuple[np.ndarray, list[np.ndarray]]]):
    """Stream new photos and their estimated looks without references or scores."""
    if not looks or any(not isinstance(label, str) or not label.strip() for label in looks):
        raise ValueError("Expected at least one named look")
    with _document(dest, "Offline contact sheet", "Private · Approximate previews") as out:
        out.write("<p>Each row starts with the decoded input, followed by the selected looks "
                  "applied to that frame.</p></header>\n")
        number = 0
        for number, (source, predictions) in enumerate(frames, 1):
            if len(predictions) != len(looks):
                raise ValueError("Expected a prediction for each look")
            out.write(f'<section><div class="row"><h2>Frame {number}</h2>'
                      '<a href="#top">Back to top</a></div><div class="photos sheet">\n')
            out.write(_preview(source, "Decoded input"))
            for label, rgb in zip(looks, predictions):
                if rgb.shape != source.shape:
                    raise ValueError("Expected all previews to match the input dimensions")
                out.write(_preview(rgb, label))
            out.write("</div></section>\n")
        if not number:
            raise ValueError("Expected at least one frame")


def write_report(dest: Path, summary: dict,
                 examples: list[tuple[str, int, np.ndarray, np.ndarray, np.ndarray]]):
    """Create a new, owner-only HTML file. Never serialize the full inventory."""
    _comparisons(dest, summary, examples, frozen=False)


def write_check(dest: Path, summary: dict, examples: list):
    """Compare a fixed profile to camera renders without disclosing capture IDs."""
    _comparisons(dest, summary, examples, frozen=True)


def _comparisons(dest, summary, examples, *, frozen):
    looks = summary["looks"]
    by_look = {slug: [] for slug in looks}
    for slug, group, source, prediction, camera in examples:
        if slug not in looks or source.shape != prediction.shape or source.shape != camera.shape:
            raise ValueError("Expected a known look and three aligned previews")
        by_look[slug].append((None if frozen else _count(group), (source, prediction, camera)))
    synthetic = summary.get("synthetic") is True
    notice = "SYNTHETIC · GENERATED SAMPLES ONLY" if synthetic else "PRIVATE · CONTAINS PHOTOS"
    labels = ("Synthetic input" if synthetic else "Decoded input",
              "Frozen LUT prediction" if frozen else "Held-out prediction",
              "Synthetic reference" if synthetic else "Camera reference")
    title = "Frozen LUT check" if frozen else "Offline approximation"
    with _document(dest, title, notice) as out:
        out.write(_CHECK if frozen else _COMPARISON)
        out.write(_SCORES)
        if not looks:
            out.write("<p>No looks qualified for comparison.</p>")
        if len(looks) > 1:
            out.write('<nav aria-label="Looks">')
            for number, slug in enumerate(looks, 1):
                out.write(f'<a href="#look-{number}">{escape(slug)}</a>')
            out.write('</nav>\n')
        for number, (slug, stats) in enumerate(looks.items(), 1):
            out.write(_heading(number, slug, stats, frozen=frozen))
            total = len(by_look[slug])
            for index, (group, images) in enumerate(by_look[slug], 1):
                prefix = "Pair " if frozen else f"Group {group} · "
                out.write(f'<div class="row"><h3>{prefix}{index} of {total}</h3>'
                          f'<a href="#look-{number}">Scores</a><a href="#top">Back to top</a>'
                          '</div><div class="photos">\n')
                for rgb, label in zip(images, labels):
                    out.write(_preview(rgb, label))
                out.write("</div>\n")
            out.write("</section>\n")
