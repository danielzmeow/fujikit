"""A synthetic sRGB sampling plan. No sensor encoding, camera or measured look."""

from hashlib import sha256
from itertools import product
import json
import os
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


_COLUMNS, _ROWS, _PITCH = 36, 22, 60
_SIZE = (_COLUMNS * _PITCH, (_ROWS + 2) * _PITCH)
_WARNING = "SYNTHETIC DIGITAL PLAN ONLY  /  NO CAMERA MEASUREMENTS"
_GRID = [(255 * i + 4) // 8 for i in range(9)]
_CENTERS = [(a + b) // 2 for a, b in zip(_GRID, _GRID[1:])]
_NEUTRALS = (1, 5, 11, 24, 40, 60, 83, 108, 132, 154, 178, 200, 220, 236, 249, 254)
_EDGES = (
    ((4, 4, 4), (251, 251, 251)),
    ((232, 24, 44), (32, 200, 188)),
    ((24, 54, 214), (228, 192, 28)),
)


def _box(col, row, inset):
    x, y = col * _PITCH, (row + 1) * _PITCH
    return [x + inset, y + inset, x + _PITCH - inset, y + _PITCH - inset]


def _placement(page, col, row, key, rgb, role, **extra):
    return {
        "id": f"{page}-{row:02d}-{col:02d}", "sample_id": key, "role": role,
        "rgb": list(rgb), "row": row, "column": col,
        "patch": _box(col, row, 0 if role == "edge" else 4),
        "sample": _box(col, row, 20), **extra,
    }


def _controls(page):
    # Repeat each neutral at left, center and right. Exclude all controls from both splits.
    for i, level in enumerate(_NEUTRALS):
        for x in (0, 17 + i % 2, 35):
            yield _placement(page, x, i + 3, f"N{i:02d}", (level,) * 3, "neutral")
    # Touching pairs test both directions. These cells have no gutter at their seam.
    for i, pair in enumerate(_EDGES):
        y = 5 + 5 * i
        for j, rgb in enumerate(pair):
            for x, row, axis in ((8 + j, y, "x"), (26, y + j, "y")):
                yield _placement(page, x, row, f"E{i}{j}", rgb, "edge",
                                 pair=f"{page}-{axis}{i}", axis=axis, side=j)


def _layout(split, levels, replica):
    page = f"{split}-{replica}"
    patches = list(_controls(page))
    reserved = {(p["column"], p["row"]) for p in patches}
    # A fixed sort key keeps positions independent of PRNG and library versions.
    # Each color moves to the opposite half and gets new neighbors on its second page.
    def order(cell):
        return sha256(f"{page}/{cell[0]}/{cell[1]}".encode("ascii")).digest()

    halves = [[], []]
    for x, y in product(range(_COLUMNS), range(_ROWS)):
        if (x, y) not in reserved:
            halves[x // (_COLUMNS // 2)].append((x, y))
    for half in halves:
        half.sort(key=order)
    for i, rgb in enumerate(product(levels, repeat=3)):
        x, y = halves[(i + (replica == "b")) % 2][i // 2]
        key = ("T" if split == "train" else "H") + f"{i:03d}"
        patches.append(_placement(page, x, y, key, rgb, split))
    return {"id": page, "preview": f"synthetic-{page}.png", "split": split,
            "placement": replica, "patches": patches}


def _new_file(path):
    return os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb")


def _draw(page, path):
    with Image.new("RGB", _SIZE, (118, 118, 118)) as image:
        draw = ImageDraw.Draw(image)
        font = ImageFont.load_default(size=24)
        for y in (0, _SIZE[1] - _PITCH):
            image.paste((24, 24, 24), (0, y, _SIZE[0], y + _PITCH))
        draw.text((18, 15), _WARNING, font=font, fill="white")
        draw.text((_SIZE[0] - 18, 15), page["id"].upper(), anchor="ra", font=font, fill="white")
        draw.text((18, _SIZE[1] - 45), "8-bit sRGB   /   DIGITAL LAYOUT   /   See manifest.json for sample IDs",
                  font=font, fill="white")
        for p in page["patches"]:
            image.paste(tuple(p["rgb"]), tuple(p["patch"]))
        with _new_file(path) as f:
            image.save(f, "PNG")


def _check_preview(path, page):
    """Use saved sample bounds, without regenerating positions from the grid."""
    with Image.open(path) as image:
        if image.format != "PNG" or image.mode != "RGB" or image.size != _SIZE:
            raise ValueError("Unexpected synthetic chart format or dimensions")
        for p in page["patches"]:
            with image.crop(tuple(p["sample"])) as center:
                if center.getextrema() != tuple((v, v) for v in p["rgb"]):
                    raise ValueError(f"Synthetic sample mismatch at {p['id']}")
    return len(page["patches"])


def _manifest():
    pages = [_layout(split, levels, replica)
             for split, levels in (("train", _GRID), ("holdout", _CENTERS))
             for replica in ("a", "b")]
    return {
        "format": "fujibench.charts.v1", "synthetic": True, "warning": _WARNING,
        "encoding": "8-bit encoded sRGB, RGB order",
        "geometry": {"width": _SIZE[0], "height": _SIZE[1], "pitch": _PITCH,
                     "columns": _COLUMNS, "rows": _ROWS, "top": _PITCH,
                     "boxes": "[left, top, right, bottom), origin top left, pixels"},
        "train_levels": _GRID, "holdout_levels": _CENTERS,
        "control_roles": ["neutral", "edge"], "pages": pages,
    }


def _encoded(manifest):
    return (json.dumps(manifest, sort_keys=True, separators=(",", ":"), allow_nan=False) + "\n").encode()


def samples(manifest: dict, split: str) -> list[tuple[int, int, int]]:
    """Return each synthetic RGB triplet in the requested split once, in ID order.

    Validate both splits even when the caller needs only one. This is a fixed,
    deterministic design, so a complete comparison also catches moved samples,
    missing repeats, corrupted controls and a holdout relabeled as training.
    Never open a preview path supplied by the caller.
    """
    if split not in ("train", "holdout"):
        raise ValueError("Choose train or holdout")
    expected = _manifest()
    try:
        matches = _encoded(manifest) == _encoded(expected)
    except (TypeError, ValueError, RecursionError):
        matches = False
    if not matches:
        raise ValueError("Expected the complete, unmodified synthetic chart plan")
    return [tuple(p["rgb"]) for page in expected["pages"]
            if page["split"] == split and page["placement"] == "a"
            for p in page["patches"] if p["role"] == split]


def plan(dest: Path) -> dict:
    """Write four previews and their manifest into a fresh private directory."""
    dest.mkdir(mode=0o700)
    manifest = _manifest()
    pages = manifest["pages"]
    patches = [p for page in pages for p in page["patches"]]
    distinct = {p["sample_id"]: tuple(p["rgb"]) for p in patches}
    if len(set(distinct.values())) != len(distinct):
        raise ValueError("Synthetic colors must be unique across sample IDs")
    for page in pages:
        _draw(page, dest / page["preview"])
    path = dest / "manifest.json"
    with _new_file(path) as f:
        f.write(_encoded(manifest))
    saved = json.loads(path.read_text(encoding="utf-8"))
    if saved != manifest:
        raise ValueError("Synthetic chart manifest failed readback")
    checked = sum(_check_preview(dest / page["preview"], page) for page in saved["pages"])
    train, holdout = len(_GRID) ** 3, len(_CENTERS) ** 3
    return {"synthetic": True, "charts": len(pages), "train": train, "holdout": holdout,
            "controls": len(distinct) - train - holdout,
            "repeats": len(patches) - len(distinct), "checked": checked}
