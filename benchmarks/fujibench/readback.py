"""Independent linear RGB check of synthetic X100VI 7300 fixture centers.

The separate mosaic check compares sensor codes exactly. Here LibRaw applies
black subtraction, camera white balance and its half-size color reconstruction.
Predict normalized RGB from the *declared integer codes*, without calling the
encoder. Compare channel medians inside each sampling box. Report residuals
without changing the scale to fit the decoder or deciding a pass threshold.
"""
from numbers import Integral
from pathlib import Path

import numpy as np
import rawpy


# Full sensor coordinates from pinned donor 7300. The LibRaw visible frame
# starts six rows down. Neither this nor half-size RGB is the JPEG crop.
_VISIBLE = (0, 6, 7752, 5184)
_SHAPE = (2589, 3876, 3)
_BLACK, _WHITE = 1023, 16383
# RAF 0xf00e is GRB, postprocess returns RGB. Unit green gain.
_GAIN = np.array([682, 302, 448], dtype=np.float64) / 302


def _ints(values, length):
    if (not isinstance(values, (list, tuple)) or len(values) != length
            or any(isinstance(v, bool) or not isinstance(v, Integral) for v in values)):
        raise ValueError("Expected integer sample bounds and RGB codes")
    return tuple(map(int, values))


def _prepare(patches):
    if not isinstance(patches, list) or not patches:
        raise ValueError("Expected at least one synthetic patch")
    left, top, right, bottom = _VISIBLE
    seen = set()
    rows = []
    for p in patches:
        if (not isinstance(p, dict) or not isinstance(p.get("id"), str) or not p["id"]
                or not isinstance(p.get("role"), str) or not p["role"] or p["id"] in seen):
            raise ValueError("Expected a role and a unique patch ID")
        seen.add(p["id"])
        box = x0, y0, x1, y1 = _ints(p.get("sample"), 4)
        if (any(v % 6 for v in box) or not left <= x0 < x1 <= right
                or not top <= y0 < y1 <= bottom):
            raise ValueError("Expected whole X-Trans tiles inside the visible frame")
        codes = _ints(p.get("codes"), 3)
        if min(codes) < 0 or max(codes) > _WHITE:
            raise ValueError("Expected 14-bit sensor codes")
        scaled = (np.array(codes) - _BLACK) * _GAIN / (_WHITE - _BLACK)
        rows.append((p["id"], p["role"], np.clip(scaled, 0, 1),
                     slice((y0 - top) // 2, (y1 - top) // 2),
                     slice((x0 - left) // 2, (x1 - left) // 2)))
    return rows


def measure(path: Path, patches: list[dict]) -> tuple[dict, np.ndarray]:
    """Return a JSON-ready report and uint16 linear RGB image, without writing.

    The caller pins and verifies the fixture before this diagnostic. Both error
    statistics pool absolute differences between the expected and measured
    RGB triplets, one vote per patch per channel. Values are in [0, 1].
    """
    rows = _prepare(patches)
    if not path.name.lower().endswith(".raf.fixture") or path.is_symlink() or not path.is_file():
        raise ValueError("Expected a regular synthetic .raf.fixture file")
    try:
        with rawpy.imread(str(path)) as raw:
            s = raw.sizes
            if ((s.raw_width, s.raw_height, s.left_margin, s.top_margin, s.width, s.height)
                    != (7872, 5196, 0, 6, 7752, 5178)):
                raise ValueError("Unexpected X100VI fixture geometry")
            image = raw.postprocess(use_camera_wb=True, no_auto_bright=True, gamma=(1, 1),
                                    output_bps=16, user_flip=0, half_size=True,
                                    output_color=rawpy.ColorSpace.raw, adjust_maximum_thr=0)
    except (OSError, rawpy.LibRawError):
        raise ValueError("LibRaw could not process the synthetic fixture") from None
    if image.dtype != np.uint16 or image.shape != _SHAPE:
        raise ValueError("Expected half-size uint16 X100VI RGB")
    results, errors = [], []
    for key, role, expected, y, x in rows:
        measured = np.median(image[y, x], axis=(0, 1)) / 65535
        error = np.abs(measured - expected)
        errors.append(error)
        results.append(dict(id=key, role=role, expected=expected.tolist(),
                            measured=measured.tolist(), max_abs_error=float(error.max())))
    return dict(count=len(results), median_abs_error=float(np.median(errors)),
                max_abs_error=float(np.max(errors)), patches=results), image
