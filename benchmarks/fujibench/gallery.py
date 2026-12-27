"""Local comparison sheet for the optional X100VI renderer."""
from html import escape
from io import BytesIO
from pathlib import Path

import numpy as np
from PIL import Image

from . import discover, imaging
from .exchange import plan
from .pipeline import _write, save
from .preview import Catalog, DECODER, decode_camera, encode_frame


_GALLERY_CSS = """
:root {
  --paper:#f7f5ed; --ink:#20201c; --accent:#ae381f; --line:#c7c5ba; --muted:#57574f;
  --serif:Georgia,"Iowan Old Style","Times New Roman",serif;
  font:100%/1.45 "Helvetica Neue","Avenir Next",Arial,sans-serif;
  background:var(--paper); color:var(--ink); -webkit-font-smoothing:antialiased
}
* {box-sizing:border-box}
[hidden] {display:none!important}
body {width:min(91%,1340px);margin:auto}
h1,h2,p,figure {margin:0}
a {text-underline-offset:.23em;color:inherit}
button,select {font:inherit;color:inherit;border:none;background:none;padding:0;min-width:0;min-height:44px;cursor:pointer}
button,a,summary {touch-action:manipulation}
:focus-visible {outline:3px solid var(--accent);outline-offset:3px}
button:hover,a:hover,summary:hover {color:var(--accent)}
header,footer,.brand,nav,.control,.source,.head {display:flex;align-items:center;gap:1rem;justify-content:space-between}
header {min-height:75px;border-bottom:1px solid var(--ink)}
header a {text-decoration:none}
.brand {font-weight:700;font-size:1.84rem;letter-spacing:-.06em;gap:9px}
.brand svg {width:39px;color:var(--accent)}
nav {font-size:.95rem;gap:2rem;font-weight:500}
.head {margin:clamp(1.5rem,3.1vw,3rem) 0;align-items:flex-end}
h1 {font:normal clamp(3.1rem,5.2vw,5rem)/1 var(--serif);letter-spacing:-.05em}
.head p {max-width:39ch;color:var(--muted);font-size:.98rem}
.book {display:grid;grid-template-columns:1fr 1fr;gap:clamp(2rem,5vw,6rem);align-items:start}
.viewer {min-width:0;position:sticky;top:.7rem}
.sheet {min-width:0}
section {display:grid;min-height:79px;grid-template-columns:1fr auto 1fr;align-items:center;border-block:1px solid var(--ink);margin-bottom:1rem}
label {display:grid;gap:3px;padding:.85rem 0 .3rem;min-width:0}
label span,.head small,.source small {font-size:.71rem;line-height:1.3;font-weight:600;letter-spacing:.12em;text-transform:uppercase;color:var(--accent)}
label:last-child {padding-left:1.2rem}
select {width:100%;min-height:36px;font-size:1rem;font-weight:500;text-overflow:ellipsis}
#swap {font-size:1.65rem;width:44px;margin-left:1rem}
#comparison {margin:auto;max-width:100%}
#stage {position:relative;isolation:isolate;user-select:none;overflow:hidden}
#stage img {width:100%;max-height:min(62svh,800px);height:auto;display:block;object-fit:contain;pointer-events:none}
#stage #top {position:absolute;inset:0;height:100%;clip-path:inset(0 50% 0 0)}
#divider {position:absolute;display:grid;place-content:center;left:50%;width:2px;height:100%;top:0;transform:translateX(-50%);background:var(--paper);box-shadow:0 0 0 1px #20201c40}
#divider span {display:grid;place-items:center;background:var(--paper);border-radius:50%;width:39px;height:39px;border:1px solid var(--ink);font-size:1.2rem}
#wipe {position:absolute;inset:0;width:100%;height:100%;margin:0;appearance:none;opacity:0;cursor:ew-resize;touch-action:pan-y}
#wipe::-webkit-slider-thumb {appearance:none;width:1px}
#wipe::-moz-range-thumb {width:1px}
#stage:has(:focus-visible) #divider span {outline:3px solid var(--accent)}
.control {gap:.65rem;margin: .4rem 0;color:var(--muted);font-size:.9rem}
#pin {text-decoration:underline;text-underline-offset:.23em;font-size:.89rem;color:var(--ink);font-weight:550;flex-shrink:0}
#pin:disabled {opacity:.5;cursor:default}
.source {border-block:1px solid var(--ink);margin-bottom:1rem;min-height:79px}
.source button {font-size:1.5rem;width:44px}
h2 {font:400 1.7rem/1.15 var(--serif);letter-spacing:-.04em;margin-right:auto}
.source small {color:var(--muted)}
main {display:grid;grid-template-columns:repeat(auto-fill,minmax(min(104px,100%),1fr));gap:1.15rem .8rem;align-items:start}
main button {position:relative;text-align:left;font-size:.85rem;line-height:1.25}
main img {display:block;width:100%;aspect-ratio:2/3;object-fit:cover;margin-bottom:.6rem}
main [aria-pressed=true] img {outline:2px solid var(--accent);outline-offset:2px}
main [aria-pressed=true] {color:var(--accent);font-weight:600}
main [data-left=true]::before {position:absolute;content:"L";font-weight:600;top:0;left:0;padding:.22rem .48rem;background:var(--ink);color:var(--paper)}
.caption {color:var(--muted);font-size:.9rem;margin:1.3rem 0}
details {margin:1rem 0;padding-block:1.15rem;border-top:1px solid var(--line)}
details p {max-width:78ch;font-size:.95rem;margin-top:.75rem}
summary {cursor:pointer;font-weight:500}
ul {margin:1.2rem 0 1.6rem;padding-left:1.3rem;line-height:1.6}
ul:empty {display:none}
footer {border-top:1px solid var(--ink);padding-block:1.25rem 2rem;flex-wrap:wrap;font-size:.9rem}
.sr {position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%)}
.single .book {display:block;max-width:900px;margin:auto}
.single .viewer {position:static}
.single #stage img {max-height:74svh}
@media (max-height:650px) {.viewer {position:static}}
@media (max-width:960px) {
  .book {gap:2rem;grid-template-columns:1.12fr 1fr}
  .head {align-items:start;flex-wrap:wrap;gap:.65rem}
  .head p {max-width:65ch}
  .source {gap:.5rem}
  h2 {font-size:1.5rem}
  #swap {margin-left:.3rem}
  label:last-child {padding-left:.4rem}
  main {grid-template-columns:repeat(auto-fill,minmax(min(85px,100%),1fr))}
}
@media (max-width:740px) {
  header {min-height:58px}
  .brand {font-size:1.33rem;gap:.32rem}
  .brand svg {width:29px}
  nav {font-size:.84rem;gap:1.1rem}
  .head {margin:1.25rem 0 1rem}
  .head p,.caption {font-size:.85rem}
  h1 {font-size:clamp(2.35rem,10vw,3.5rem)}
  .book {display:block}
  .viewer {position:static}
  #stage img {max-height:min(46svh,490px)}
  section {margin-bottom:.75rem;min-height:0}
  label {padding:.55rem 0 .2rem}
  .control {font-size:.81rem;margin:.12rem 0}
  .source {min-height:52px;border-bottom:none;margin:0}
  .source small {letter-spacing:0}
  .source button {width:34px}
  main {display:flex;gap:.85rem;overflow-x:auto;scroll-snap-type:x proximity;overscroll-behavior-x:contain;margin:0 -.42rem;padding:.38rem .42rem .85rem}
  main button {min-width:clamp(76px,21vw,102px);scroll-snap-align:center;font-size:.79rem}
  main img {margin-bottom:.5rem}
  .caption {margin-top:.35rem}
  footer {gap:.85rem;font-size:.82rem}
}
"""


_GALLERY_JS = """
const by = id => document.getElementById(id)
const items = Array.from(document.querySelectorAll('main button'))
// A visibly different first pair makes the divider clear on the public sample.
const start = items.findIndex(item => item.dataset.src === 'acros-r.jpg')
let left = 0, right = items.length > 1 ? 1 : 0
if (items[0].dataset.src === 'camera.jpg' && start > 0) right = start
function show() {
  by('leftMenu').selectedIndex = left
  by('rightMenu').selectedIndex = right
  by('top').src = items[left].dataset.src
  by('top').alt = 'Left, ' + items[left].textContent
  by('right').src = items[right].dataset.src
  by('right').alt = items.length === 1 ? items[right].textContent : 'Right, ' + items[right].textContent
  by('label').textContent = items[left].textContent + ' / ' + items[right].textContent
  by('position').textContent = (right + 1) + ' / ' + items.length
  by('pin').disabled = left === right
  items.forEach((b,i) => {
    b.setAttribute('aria-pressed', String(i === right))
    b.dataset.left = String(i === left)
  })
  const strip = by('strip')
  if (strip.scrollWidth > strip.clientWidth) {
    const b = items[right]
    strip.scrollLeft += b.getBoundingClientRect().left - strip.getBoundingClientRect().left -
      (strip.clientWidth - b.offsetWidth) / 2
  }
}
function advance(delta) {
  right = (right + delta + items.length) % items.length
  show()
}
by('leftMenu').onchange = e => {left = e.target.selectedIndex; show()}
by('rightMenu').onchange = e => {right = e.target.selectedIndex; show()}
by('previous').onclick = () => advance(-1)
by('next').onclick = () => advance(1)
by('swap').onclick = () => { [left,right] = [right,left]; show() }
by('pin').onclick = () => {left = right; show()}
items.forEach((item, i) => item.onclick = () => {
  right = i
  show()
  const rect = by('stage').getBoundingClientRect()
  if (rect.top < 0 || rect.bottom > innerHeight) by('stage').scrollIntoView({block:'center'})
})
// Align the draggable area with the actual exposed frame, including portrait RAFs.
const rightImage = by('right')
function fitFrame() {
  if (!rightImage.naturalHeight) return
  const height = parseFloat(getComputedStyle(rightImage).maxHeight)
  by('comparison').style.maxWidth = height * rightImage.naturalWidth / rightImage.naturalHeight + 'px'
}
rightImage.onload = fitFrame
window.onresize = fitFrame
fitFrame()
const wipe = by('wipe')
wipe.oninput = () => {
  by('top').style.clipPath = 'inset(0 ' + (100 - wipe.value) + '% 0 0)'
  by('divider').style.left = wipe.value + '%'
}
document.onkeydown = event => {
  if (event.target.tagName === 'SELECT' || event.target === wipe || event.ctrlKey || event.metaKey || event.altKey) return
  if (['ArrowLeft','ArrowRight'].includes(event.key) && items.length > 1) {
    event.preventDefault()
    advance(event.key === 'ArrowRight' ? 1 : -1)
    if (items.includes(event.target)) items[right].focus({preventScroll:true})
  }
}
show()
"""


def _document(looks, warnings, *, public=False):
    # All image URLs and labels come from the pinned catalog, never a photo or recipe name.
    first = next(iter(looks))
    single = len(looks) == 1
    hidden = ' hidden' if single else ''
    title = 'Film <em>comparison</em>' if not single else escape(looks[first])
    intro = ('Camera Provia is the original JPEG. The 20 film simulations are software approximations.' if public
             else 'Approximate base simulation.' if single else 'Offline approximations of X100VI base simulations.')
    links = """<nav><a href="../recipes/">Recipes</a><a href="https://maam00.github.io/fujikit/lab/">Browser lab</a></nav>""" if public else ""
    footer = """<footer><a href="../">FujiKit SDK</a><a href="https://github.com/maam00/fujikit/releases/tag/bench-v0.4.0">Download Swift and Python tools</a><a href="NOTICE.txt">Data license</a></footer>""" if public else ""
    credit = """<p>Only the Provia camera JPEG came from the camera. All 20 software previews are approximations. The images were aligned, trimmed and resized for comparison.
<a href="https://raw.pixls.us/getfile.php/7300/exif/DSCF0074.RAF.exif.txt">Sample 7300</a>
from raw.pixls.us (<a href="https://creativecommons.org/publicdomain/zero/1.0/">CC0</a>), firmware 1.01.
<a href="https://github.com/pch/rawmakase/pull/1458">Measurements by RAWmakase contributors</a> ·
<a href="https://github.com/maam00/fujikit/tree/main/benchmarks">Try your RAF locally</a>.</p>""" if public else ""
    buttons = "".join(
        f'<button data-src="{slug}.jpg"><img loading="lazy" alt="" src="{slug}.jpg">'
        f'<span>{escape(name)}</span></button>' for slug, name in looks.items())
    options = "".join(f"<option>{escape(name)}</option>" for name in looks.values())
    notes = "".join(f"<li>{escape(note)}</li>" for note in warnings)
    brand = """<svg aria-hidden="true" viewBox="0 0 56 40" width="39" height="30" fill="currentColor"><path d="M0 38 14 2h10L10 38zm15 0L29 2h10L25 38zm15 0L44 2h10L40 38z"/></svg>FujiKit"""
    wordmark = f'<a class="brand" href="../">{brand}</a>' if public else f'<span class="brand">{brand}</span>'
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self' file:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; base-uri 'none'; connect-src 'none'; form-action 'none'">
<title>X100VI · Compare simulations · FujiKit</title>
<style>{_GALLERY_CSS}</style></head>
<body class="{'single' if single else 'multiple'}">
<header>{wordmark}{links}</header>
<div class="head"><div><small>X100VI · {'20 looks' if public else 'Local preview'}</small>
<h1>{title}</h1></div><p>{intro}</p></div>
<div class="book">
<div class="viewer">
<section aria-label="Comparison choices"{hidden}>
<label><span>Left</span><select id="leftMenu">{options}</select></label>
<button id="swap" aria-label="Swap left and right">⇄</button>
<label><span>Right</span><select id="rightMenu">{options}</select></label>
</section>
<div id="comparison">
<figure id="stage"><img id="right" src="{first}.jpg" alt="Selection">
<img id="top" src="{first}.jpg" alt="Pinned"{hidden}>
<span id="divider" aria-hidden="true"{hidden}><span>↔</span></span>
<input id="wipe" aria-label="Drag to compare" type="range" min="0" max="100" value="50"{hidden}>
</figure></div>
<div class="control"{hidden}><span>Drag the divider to compare.</span><button id="pin">Pin right on left</button></div>
<span id="label" class="sr" aria-live="polite"></span>
</div>
<div class="sheet"{hidden}>
<div class="source"><h2>Contact sheet</h2><small id="position"></small>
<button id="previous" aria-label="Previous right image">←</button>
<button id="next" aria-label="Next right image">→</button></div>
<main id="strip" aria-label="Select right image">{buttons}</main>
<p class="caption">Tap a frame or use ← and → to change the right side.</p>
</div></div>
<ul>{notes}</ul>
<details><summary>How the previews were made</summary>{credit}
<p>Approximate base simulations from RAWmakase measurements. As-shot white balance. Measured on firmware 1.32 at ISO 125, DR100.
No grain, sharpening, lens corrections or custom adjustments.</p></details>
{footer}
<script>{_GALLERY_JS}</script></body></html>
""".encode()


def render(raf: Path, out: Path, *, slugs=None, recipe=None, frame=False, edge=1200):
    catalog = Catalog.bundled()
    mapping = None
    warnings = []
    if recipe is not None:
        if slugs:
            raise ValueError("Select either a recipe document or explicit simulations")
        mapping = plan(recipe)
        slugs = list(dict.fromkeys(item["simulation"] for item in mapping["looks"]))
        for row in mapping["looks"]:
            changes = ", ".join(row["settingsOutsideMeasurement"])
            if changes:
                warnings.append(f"Look {row['position']} · {row['simulation']} · outside the measured settings: {changes}.")
        warnings.append("Base simulations only. Repeated simulations share one image.")
    if slugs and (len(set(slugs)) != len(slugs) or any(s not in catalog.looks for s in slugs)):
        raise ValueError("Choose distinct simulation IDs from fujibench looks")
    looks = {slug: catalog.looks[slug] for slug in slugs} if slugs else catalog.looks
    if raf.suffix.lower() != ".raf" or raf.is_symlink() or not raf.is_file():
        raise ValueError("Expected a regular RAF file")
    (_, tags), = discover._metadata([raf.resolve(strict=True)])
    model, firmware, zoom = discover._raw_info(tags)
    if tags.get("ExifIFD:ISO") != 125:
        warnings.append("ISO 125 is unconfirmed or different. Sensor noise and exposure response may vary.")
    if firmware != "1.32":
        warnings.append("The source firmware differs from the measured firmware (1.32).")
    if tags.get("FujiFilm:DevelopmentDynamicRange") != 100 or tags.get("FujiFilm:DRangePriority", "Off") != "Off":
        warnings.append("DR100 is unconfirmed or different. Brightness and highlights may differ substantially.")
    if (tags.get("FujiFilm:WhiteBalance") != "Auto"
            or tags.get("FujiFilm:WhiteBalanceFineTune") != "Red +0, Blue +0"):
        warnings.append("Auto WB with zero shifts is unconfirmed or different. Color may differ.")
    rgb = imaging.frame(decode_camera(raf, long_edge=edge), zoom)
    receipt = dict(format="fujibench.render.v1", model=model, firmware=firmware,
                   decoder=DECODER, tableSHA256=catalog.digest, scope="base-simulations-only",
                   zoom=zoom, width=rgb.shape[1], height=rgb.shape[0], warnings=warnings,
                   simulations=list(looks), recipe=mapping, frame=frame)
    out.mkdir(mode=0o700)
    if frame:
        _write(out/"input.fkrgb", encode_frame(rgb))
    for slug in looks:
        _jpeg(out/f"{slug}.jpg", catalog.render(rgb, slug))
    _write(out/"index.html", _document(looks, warnings))
    save(out/"summary.json", receipt)
    return receipt


def _jpeg(path, samples, quality=95):
    pixels = np.rint(samples*255).astype(np.uint8)
    buf = BytesIO()
    Image.fromarray(pixels).save(buf, format="JPEG", quality=quality, subsampling=0)
    _write(path, buf.getvalue())


def public_gallery(out, catalog, linear, camera):
    """Only called after the hash-locked Provia control passes geometry checks."""
    looks = {"camera": "Camera Provia", **catalog.looks}
    _jpeg(out/"camera.jpg", camera, quality=86)
    for slug in catalog.looks:
        _jpeg(out/f"{slug}.jpg", catalog.render(linear, slug), quality=86)
    _write(out/"index.html", _document(looks, [], public=True))
