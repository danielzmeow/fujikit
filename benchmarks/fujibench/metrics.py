"""Sample aligned sRGB images and measure paired colours. See ../METHOD.md."""

import numpy as np
from skimage.color import deltaE_ciede2000, rgb2lab


_SIDE = 8
# Thresholds in 8-bit display levels. Freeze these before comparing models.
_RAIL = 1.5
_MAX_RANGE = 20
_MAX_STD = 5
_MAX_QUADRANT_SPREAD = 6


def _pair(a, b, ndim):
    a, b = np.asarray(a), np.asarray(b)
    if a.shape != b.shape or a.ndim != ndim or a.shape[-1] != 3:
        shape = "(H, W, 3)" if ndim == 3 else "(N, 3)"
        raise ValueError(f"expected matching {shape} sRGB arrays")
    for image in (a, b):
        if image.dtype.kind != "f":
            raise ValueError("sRGB values must be floating point in [0, 1]")
        # min and max propagate NaNs. Check even the borders outside the grid.
        if image.size and not (image.min() >= 0 and image.max() <= 1):
            raise ValueError("sRGB values must be finite and in [0, 1]")
    return a, b


def _measure(image, rows, cols):
    """Compute channel means and a mask, bounding pixel scratch space by strips."""
    top, left = ((size % _SIDE) // 2 for size in image.shape[:2])
    width = cols * _SIDE
    means = np.empty((rows, cols, 3), dtype=np.float64)
    keep = np.ones((rows, cols), dtype=bool)
    half = _SIDE // 2
    for first in range(0, rows, 32):
        end = min(rows, first + 32)
        selected = keep[first:end]
        strip = image[top + first * _SIDE:top + end * _SIDE, left:left + width]
        for channel in range(3):
            # Compare channels separately so isoluminant edges are caught too.
            values = strip[..., channel].astype(np.float64) * 255
            blocks = values.reshape(end - first, _SIDE, cols, _SIDE)
            low = blocks.min(axis=(1, 3))
            high = blocks.max(axis=(1, 3))
            selected &= (low > _RAIL) & (high < 255 - _RAIL)
            selected &= high - low <= _MAX_RANGE
            selected &= blocks.std(axis=(1, 3)) <= _MAX_STD
            # A shallow step can pass a variance test but still bias a pair
            # under small residual registration errors.
            quadrants = values.reshape(end - first, 2, half, cols, 2, half)
            averages = quadrants.mean(axis=(2, 5))
            selected &= np.ptp(averages, axis=(1, 3)) <= _MAX_QUADRANT_SPREAD
            means[first:end, :, channel] = averages.mean(axis=(1, 3)) / 255
    return means, keep


def patches(source, target):
    """Return paired (N, 3) sRGB means and the fraction of full blocks kept.

    Use the common aligned area, without padding. Call once per pair before
    fitting or predicting. No admissible blocks gives empty arrays and 0.0.
    """
    x, y, mask = masked_samples(source, target)
    return x, y, float(mask.mean()) if mask.size else 0.0


def masked_samples(source, target):
    """Also expose the common mask for a second decode on exactly the same grid."""
    source, target = _pair(source, target, 3)
    rows, cols = (size // _SIDE for size in source.shape[:2])
    if not rows or not cols:
        return np.empty((0, 3)), np.empty((0, 3)), np.zeros((rows, cols), dtype=bool)
    x, sx = _measure(source, rows, cols)
    y, sy = _measure(target, rows, cols)
    keep = sx & sy
    return x[keep], y[keep], keep


def errors(pred, target, *, mono: bool = False):
    """Return one CIEDE2000 or absolute L* error per sRGB pair, without masking."""
    pred, target = _pair(pred, target, 2)
    a, b = (rgb2lab(x.astype(np.float64, copy=False), illuminant="D65", observer="2")
            for x in (pred, target))
    if mono:
        return np.abs(a[:, 0] - b[:, 0])
    return deltaE_ciede2000(a, b)
