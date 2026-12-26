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


def _document(looks, warnings, *, public=False):
    # All image URLs and labels come from the pinned catalog, never a photo or recipe name.
    first = next(iter(looks))
    heading = "X100VI · Compare 20 looks" if public else (
        f"X100VI · {len(looks)} offline preview" + ("s" if len(looks) > 1 else ""))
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
    return f"""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self' file:; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<title>X100VI · Compare simulations</title>
<style>
a{{color:#f3b872}}body{{color:#ebebe8;background:#171716;font:16px system-ui;margin:auto;max-width:1140px;padding:1rem}}
main{{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,155px),1fr));gap:.8rem}}
select,button{{background:#222;color:inherit;font:inherit;border:2px solid transparent;padding:.4rem;cursor:pointer}}
button[aria-pressed=true]{{border-color:#f3b872}}button:focus-visible{{outline:3px solid white}}
img{{display:block;width:100%;object-fit:contain}}button img{{height:180px;margin-bottom:.4rem}}
h1{{font-size:clamp(1.35rem,3.8vw,2rem);margin:0}}
section:not([hidden]){{display:grid;grid-template-columns:1fr 1fr;gap:.6rem;margin:.8rem 0}}
label{{display:grid;min-width:0;gap:.3rem;color:#eee}}
select{{width:100%;min-width:0;background:#353532}}
#stage{{position:relative;margin:0 auto;background:#080808;cursor:ew-resize;touch-action:pan-y}}
#stage img{{height:min(59vh,740px);user-select:none;pointer-events:none}}
#divider{{position:absolute;inset:0 auto 0 50%;width:2px;background:#fffd;box-shadow:0 0 3px #0008}}
details{{margin:1em 0}}summary{{cursor:pointer}}
#top{{position:absolute;inset:0;clip-path:inset(0 50% 0 0)}}
input{{width:100%;margin:.65rem 0;accent-color:#f3b872}}p,li{{line-height:1.5}}
</style><header><h1>{heading}</h1>
<p>{'Drag to compare. Only Camera Provia is a real camera JPEG.' if public else 'Drag to compare these approximate previews.'}</p>
<section><label>Left<select id="leftMenu">{options}</select></label>
<label>Right<select id="rightMenu">{options}</select></label></section></header>
<div id="comparison">
<figure id="stage"><img id="right" src="{first}.jpg" alt="Selection"><img id="top" src="{first}.jpg" alt="Pinned"><span id="divider"></span></figure>
<input id="wipe" aria-label="Drag to compare" type="range" min="0" max="100" value="50"></div>
<button id="pin">Pin right on left</button> <span id="label" aria-live="polite"></span>
<ul>{notes}</ul>
<details><summary>How the previews were made</summary>{credit}
<p>Approximate base simulations from RAWmakase measurements. As-shot white balance. Measured on firmware 1.32 at ISO 125, DR100.
No grain, sharpening, lens corrections or custom adjustments.</p></details>
<p>Tap a thumbnail or use ← and → to change the right side.</p>
<main>{buttons}</main>
<script>
const by=id=>document.getElementById(id), items=Array.from(document.querySelectorAll('main button'));
let left=0,right=items.length>1?1:0;
function show() {{
  by('leftMenu').selectedIndex=left;
  by('rightMenu').selectedIndex=right;
  by('top').src=items[left].dataset.src;
  by('right').src=items[right].dataset.src;
  by('label').textContent=items[left].textContent+'  /  '+items[right].textContent;
  items.forEach((b,i)=>b.setAttribute('aria-pressed',String(i===right)));
}}
if(items.length===1){{
  for(const el of ['wipe','divider','pin','leftMenu','rightMenu'])by(el).hidden=true;
  document.querySelector('section').hidden=true;
  document.querySelector('header p').textContent='Approximate base simulation';
}}
by('leftMenu').onchange=e=>{{left=e.target.selectedIndex;show()}};
by('rightMenu').onchange=e=>{{right=e.target.selectedIndex;show()}};
items.forEach((b,i)=>b.onclick=()=>{{right=i;show();by('comparison').scrollIntoView({{block:'center'}})}});
by('pin').onclick=()=>{{left=right;show()}};
const wipe=by('wipe'), stage=by('stage');
function draw() {{
  by('top').style.clipPath='inset(0 '+(100-wipe.value)+'% 0 0)';
  by('divider').style.left=wipe.value+'%';
}}
function drag(e){{
  const box=stage.getBoundingClientRect();
  wipe.value=100*(e.clientX-box.left)/box.width;draw();
}}
stage.onpointerdown=e=>{{stage.setPointerCapture(e.pointerId);drag(e)}};
stage.onpointermove=e=>{{if(stage.hasPointerCapture(e.pointerId))drag(e)}};
wipe.oninput=draw;
function resize(){{
  const img=by('right');
  if(img.naturalHeight)by('comparison').style.maxWidth=img.clientHeight*img.naturalWidth/img.naturalHeight+'px';
}}
by('comparison').style.margin='auto';by('right').onload=resize;window.onresize=resize;resize();
document.onkeydown=e=>{{
  if(e.target.tagName==='SELECT'||e.target===by('wipe')||e.ctrlKey||e.metaKey||e.altKey)return;
  if(['ArrowLeft','ArrowRight'].includes(e.key)){{
    right=(right+(e.key==='ArrowRight'?1:-1)+items.length)%items.length;show();
  }}
}};
show();
</script></html>""".encode()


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
