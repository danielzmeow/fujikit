"""Offline LibRaw readback for synthetic copies of X100VI donor 7300.

Coordinates refer to the full sensor, including margins and before rotation.
The caller pins the source and checks the container outside the mosaic.
"""
from numbers import Integral
from pathlib import Path

import numpy as np
import rawpy


_SHAPE = (5196, 7872)
_WHITE = 16383
# Measured from the unmodified donor at sensor origin. Never infer this from
# the candidate's tags, or a shifted writer and reader could agree in error.
_CFA = np.array([
    [1, 1, 0, 1, 1, 2],
    [1, 1, 2, 1, 1, 0],
    [2, 0, 1, 0, 2, 1],
    [1, 1, 2, 1, 1, 0],
    [1, 1, 0, 1, 1, 2],
    [0, 2, 1, 2, 0, 1],
], dtype=np.uint8)


def _integers(values, length):
    if (not isinstance(values, (list, tuple)) or len(values) != length
            or any(isinstance(v, bool) or not isinstance(v, Integral) for v in values)):
        raise ValueError("Expected integer sensor coordinates and RGB codes")
    return tuple(map(int, values))


def _layout(patches, shape):
    if not isinstance(patches, list) or not patches:
        raise ValueError("Expected at least one synthetic patch")
    rows, cols = shape
    plan = []
    for p in patches:
        if not isinstance(p, dict):
            raise ValueError("Invalid patch description")
        box = x, y, right, bottom = _integers(p.get("patch"), 4)
        sample = a, b, end_x, end_y = _integers(p.get("sample"), 4)
        if not (0 <= x <= a < end_x <= right <= cols and
                0 <= y <= b < end_y <= bottom <= rows):
            raise ValueError("Patch or sample outside its bounds")
        codes = _integers(p.get("codes"), 3)
        if min(codes) < 0 or max(codes) > _WHITE:
            raise ValueError("Patch codes must fit 14 bits")
        plan.append((box, sample, codes))
    # Disjoint half-open rectangles allow touching edges and unique counts.
    active = []
    for (x, y, right, bottom), _, _ in sorted(plan):
        active = [box for box in active if box[0] > x]
        if any(lo < bottom and y < hi for _, lo, hi in active):
            raise ValueError("Overlapping synthetic patches")
        active.append((right, y, bottom))
    return plan


def _readback(actual, colors, expected, plan):
    rows, cols = expected.shape
    if (actual.shape != expected.shape or actual.dtype != np.uint16
            or colors.shape != expected.shape or colors.dtype != np.uint8):
        raise ValueError("Unexpected full mosaic or CFA dimensions or type")
    # Compare every decoded value, including gutters and sensor margins.
    # Bound scratch space instead of tiling the CFA over the entire frame.
    for top in range(0, rows, 96):
        strip = slice(top, top + 96)
        if not np.array_equal(actual[strip], expected[strip]):
            raise ValueError("Decoded sensor values differ from expected mosaic")
        tiled = colors[strip].reshape(-1, 6, cols // 6, 6)
        if not np.all(tiled == _CFA[:, None, :]):
            raise ValueError("Decoded CFA disagrees with the pinned X-Trans phase")

    counts = np.zeros(3, dtype=np.int64)
    for (x, y, right, bottom), (a, b, end_x, end_y), codes in plan:
        # Check declarations independently of the expected mosaic. A mistake
        # in the chart generator could otherwise pass a lossless round trip.
        palette = np.array(codes, dtype=np.uint16)
        col = np.arange(x, right) % 6
        for start in range(y, bottom, 96):
            stop = min(bottom, start + 96)
            row = np.arange(start, stop)[:, None] % 6
            declared = palette[_CFA[row, col]]
            if not np.array_equal(actual[start:stop, x:right], declared):
                raise ValueError("Full patch disagrees with declared RGB codes")

        # Full-patch equality proves each present sample channel has exactly
        # one unique DN. Require all three channels, including on neutral grey.
        sample = colors[b:end_y, a:end_x]
        present = np.array([np.count_nonzero(sample == c) for c in range(3)])
        if not present.all():
            raise ValueError("Sample does not include every CFA channel")
        counts += present
    return dict(pixels=int(actual.size), patches=len(plan),
                sample_pixels=int(counts.sum()), sample_rgb_counts=counts.tolist())


def verify(path: Path, expected: np.ndarray, patches: list[dict]) -> dict:
    """Prove exact sample preservation by LibRaw, without any camera operation."""
    if (not isinstance(expected, np.ndarray) or expected.dtype != np.uint16
            or expected.shape != _SHAPE or expected.max() > _WHITE):
        raise ValueError("Expected the full X100VI uint16 mosaic with 14-bit values")
    plan = _layout(patches, expected.shape)
    try:
        with rawpy.imread(str(path)) as raw:
            if (raw.raw_type != rawpy.RawType.Flat or raw.num_colors != 3
                    or raw.color_desc != b"RGBG" or raw.white_level != _WHITE
                    or not np.array_equal(raw.raw_pattern, _CFA)):
                raise ValueError("Unexpected X100VI sensor or CFA metadata")
            return _readback(raw.raw_image, raw.raw_colors, expected, plan)
    except (OSError, rawpy.LibRawError):
        raise ValueError("LibRaw could not decode the synthetic RAF") from None
