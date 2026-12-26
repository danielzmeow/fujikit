"""Offline X100VI sensor experiment for one hash-pinned public RAW.

No USB, camera writes or network access. A fixture keeps the donor's original
JPEG preview and metadata. Never treat one as a photograph or as a validated
input for a physical device.
"""
import hashlib
import math
import os
from pathlib import Path
import tempfile

import numpy as np

from . import charts
from .pipeline import save

DONOR_URL = "https://raw.pixls.us/data/Fujifilm/X100VI/DSCF0074.RAF"
DONOR_SHA256 = "8e5e4d8d2e0a865ca79b3d40734b6abc2f4b00281afea8b9bd3d8c29808f2fb3"
OFFSET = 5_777_920
SHAPE = (5196, 7872)
FILE_SIZE = OFFSET + 2 * math.prod(SHAPE)
VISIBLE = (0, 6, 7752, 5184)
CANVAS = (96, 78, 7656, 5118)
BLACK, WHITE = 1023, 16383
WB = (682, 302, 448)
HEADROOM = .90  # maximum share of the range after the nominal WB gains
_PATTERN = np.array([[1, 1, 0, 1, 1, 2], [1, 1, 2, 1, 1, 0],
                     [2, 0, 1, 0, 2, 1], [1, 1, 2, 1, 1, 0],
                     [1, 1, 0, 1, 1, 2], [0, 2, 1, 2, 0, 1]])


def codes(linear):
    """Encode normalized, white-balanced camera RGB as three 14-bit sensor values."""
    if len(linear) != 3 or not all(0 <= channel <= 1 for channel in linear):
        raise ValueError("Expected three linear values in [0,1]")
    scale = HEADROOM * (WHITE - BLACK)
    return [BLACK + round(float(channel) * scale * min(WB) / gain)
            for channel, gain in zip(linear, WB)]


def _encode(levels):
    # Reuse the digital plan's sampling density. Channel axes here are camera RGB.
    def inverse(v):
        u = v / 255
        return u / 12.92 if u <= .04045 else ((u + .055) / 1.055) ** 2.4
    return codes([inverse(channel) for channel in levels])


def _project(box):
    # Scale 2160 by 1440 to the working area. Round edges to full X-Trans tiles.
    return [origin + 6 * ((v * 7 + 6) // 12) for v, origin in zip(box, CANVAS[:2] * 2)]


def _colors():
    manifest = charts._manifest()
    seen = {}
    result = []
    for page in manifest["pages"]:
        locations = []
        for p in page["patches"]:
            value = _encode(p["rgb"])
            label = p["sample_id"]
            if seen.setdefault(tuple(value), label) != label:
                raise ValueError("Quantization merged distinct sample IDs")
            locations.append(dict(id=p["id"], role=p["role"], sample_id=label,
                                  patch=_project(p["patch"]), sample=_project(p["sample"]),
                                  levels=p["rgb"], codes=value))
        result.append(dict(id=page["id"], split=page["split"], patches=locations,
                           background=_encode([118]*3)))
    return result


def layouts():
    from .pilots import pilots
    return [*pilots(), *_colors()]


def _source(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size != FILE_SIZE:
        raise ValueError("Expected the exact unmodified raw.pixls.us X100VI sample 7300")
    with path.open("rb") as stream:
        data = stream.read(FILE_SIZE + 1)
    if len(data) != FILE_SIZE or hashlib.sha256(data).hexdigest() != DONOR_SHA256:
        raise ValueError("Donor checksum mismatch. Use only raw.pixls.us sample 7300")
    return data


def _paint(array, box, rgb):
    x, y, right, bottom = box
    if (not (0 <= x < right <= array.shape[1] and 0 <= y < bottom <= array.shape[0])
            or any(type(v) is not int or v % 6 for v in box)
            or len(rgb) != 3 or not all(type(v) is int and BLACK <= v <= WHITE for v in rgb)):
        raise ValueError("Invalid tile bounds or sensor codes")
    block = np.asarray(rgb, dtype=np.uint16)[_PATTERN]
    # Tile directly into the strided source region without allocating a second plane.
    region = array[y:bottom, x:right]
    region.reshape((bottom-y)//6, 6, (right-x)//6, 6)[:] = block[None, :, None, :]


def _plane(data, page):
    sensor = np.frombuffer(data, dtype="<u2", offset=OFFSET).reshape(SHAPE).copy()
    _paint(sensor, VISIBLE, page["background"])
    for patch in page["patches"]:
        x, y, right, bottom = patch["patch"]
        if not (CANVAS[0] <= x < right <= CANVAS[2] and CANVAS[1] <= y < bottom <= CANVAS[3]):
            raise ValueError("Patch outside working area")
        _paint(sensor, patch["patch"], patch["codes"])
    return sensor


def _write_copy(path, source, plane):
    if plane.shape != SHAPE or plane.dtype != np.dtype("<u2"):
        raise ValueError("Unexpected sensor geometry or encoding")
    with open(path, "xb", opener=lambda p, f: os.open(p, f, 0o600)) as stream:
        stream.write(memoryview(source)[:OFFSET])
        stream.write(memoryview(plane).cast("B"))
    with path.open("rb") as stream:
        if stream.read(OFFSET) != source[:OFFSET] or path.stat().st_size != FILE_SIZE:
            raise ValueError("Container prefix or size changed")
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def _repeats(entries):
    """Check position repeatability across the color pages, excluding all pilots."""
    by_color = {}
    for entry in entries:
        for patch, reading in zip(entry["layout"]["patches"], entry["centers"], strict=True):
            if patch["id"] != reading["id"]:
                raise ValueError("Center readings out of order")
            key = patch.get("sample_id")
            if not key:
                continue
            codes, values = by_color.setdefault(key, (patch["codes"], []))
            if codes != patch["codes"]:
                raise ValueError("Inconsistent repeated sensor values")
            values.append(reading["measured"])
    if not by_color or any(len(samples) < 2 for _, samples in by_color.values()):
        raise ValueError("Missing repeated colors")
    return dict(unique=len(by_color), max_linear_range=max(
        float(np.ptp(samples, axis=0).max()) for _, samples in by_color.values()))


def _overview(dest, summary, thumbs):
    from .report import _document, _preview
    with _document(dest, "Sensor readback", "SYNTHETIC · OFFLINE ONLY") as out:
        out.write(f'<p>All {summary["mosaic_pixels"]:,} sensor values matched after reopening '
                  f'{summary["pages"]} test files. Each page was then decoded to half-size '
                  'camera RGB using LibRaw. These diagrams show the decoded data in sensor '
                  'orientation with a display curve for visibility.</p>'
                  '<p>Errors below are the largest absolute differences across patch-center '
                  'channel medians, in 16-bit steps. A small error tests the synthetic input '
                  'path only. No camera, Fujifilm color processing or film simulation was used.</p>'
                  '</header><section class="photos">')
        for page, thumb in zip(summary["results"], thumbs, strict=True):
            label = (f'{page["id"]} · {page["patches"]} patches · '
                     f'max {page["max_abs_error"] * 65535:.3f} steps')
            out.write(_preview(thumb, label))
        out.write('</section>')


def _thumbnail(image):
    import cv2 as cv
    # Only use our fully replaced working rectangle. Exclude the original margins.
    x, y, right, bottom = CANVAS
    area = image[(y-6)//2:(bottom-6)//2, x//2:right//2]
    small = cv.resize(area, (516, 344), interpolation=cv.INTER_AREA).astype(np.float32) / 65535
    return np.where(small <= .0031308, 12.92 * small,
                    1.055 * small ** (1 / 2.4) - .055).clip(0, 1)


def _exercise(source, page, folder):
    from . import readback, roundtrip
    path = folder / (page["id"] + ".raf.fixture")
    plane = _plane(source, page)
    digest = _write_copy(path, source, plane)
    stats = roundtrip.verify(path, plane, page["patches"])
    del plane
    measured, image = readback.measure(path, page["patches"])
    centers = measured.pop("patches")
    if stats["patches"] != measured.pop("count"):
        raise ValueError("Mosaic and measurement count mismatch")
    stats.update(measured, id=page["id"], fixture_sha256=digest)
    return stats, dict(layout=page, centers=centers), _thumbnail(image)


def run(donor: Path, dest: Path, *, keep_fixtures=False):
    """Build and independently measure each fixed page. Write summary last."""
    import rawpy
    source = _source(donor)
    dest.mkdir(mode=0o700)
    entries, results, thumbs = [], [], []
    # By default at most one ephemeral copy exists at a time. Retained fixtures
    # contain the original metadata, so retention requires an explicit flag.
    for page in layouts():
        with tempfile.TemporaryDirectory(dir=dest) as scratch:
            stats, entry, thumb = _exercise(source, page, Path(scratch))
            if keep_fixtures:
                name = page["id"] + ".raf.fixture"
                os.link(Path(scratch) / name, dest / name)
        results.append(stats)
        entries.append(entry)
        thumbs.append(thumb)
    summary = dict(
        format="fujibench.sensor.v1", synthetic=True, camera_tested=False,
        model="X100VI", donor_firmware="1.01", donor_url=DONOR_URL, donor_sha256=DONOR_SHA256,
        libraw=list(rawpy.libraw_version), rawpy=rawpy.__version__, retained=keep_fixtures,
        pages=len(entries), results=results, repeats=_repeats(entries),
        mosaic_pixels=sum(r["pixels"] for r in results),
        patches=sum(r["patches"] for r in results),
        sample_pixels=sum(r["sample_pixels"] for r in results),
        max_abs_error=max(r["max_abs_error"] for r in results))
    save(dest / "measurements.json", dict(format="fujibench.sensor-centers.v1", synthetic=True,
         axes="Unrotated full sensor pixels, [left,top,right,bottom)", canvas=CANVAS,
         visible=VISIBLE, black=BLACK, white=WHITE, camera_wb=WB, peak=HEADROOM, pages=entries))
    _overview(dest / "readback.html", summary, thumbs)
    save(dest / "summary.json", summary)
    return summary
