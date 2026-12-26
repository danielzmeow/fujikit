"""Offline input transform and geometry. References never enter the RAW decoder."""
from pathlib import Path

import cv2 as cv
import numpy as np
import rawpy
from PIL import Image, ImageOps

LONG_EDGE = 1200
DECODER = "libraw-half-as-shot-linear-srgb-v1"
cv.setNumThreads(1)


def _size(shape, width):
    height, length = shape[:2]
    factor = width / max(height, length)
    return round(length * factor), round(height * factor)


def decode(path: Path) -> np.ndarray:
    """Use X-Trans sensor data and as-shot WB. No embedded JPEG or auto exposure."""
    with rawpy.imread(str(path)) as raw:
        pixels = raw.postprocess(
            half_size=True, use_camera_wb=True, use_auto_wb=False,
            no_auto_bright=True, gamma=(1, 1), output_bps=16,
            output_color=rawpy.ColorSpace.sRGB,
        )
    reduced = cv.resize(pixels, _size(pixels.shape, LONG_EDGE), interpolation=cv.INTER_AREA)
    linear = reduced.astype(np.float32) / 65535
    return np.where(linear <= 0.0031308, 12.92 * linear,
                    1.055 * linear ** (1 / 2.4) - 0.055).clip(0, 1)


def frame(source, zoom):
    """Apply only the recorded centered digital-teleconverter crop before alignment."""
    if not 1 <= zoom <= 2.05:
        raise ValueError("Unsupported digital zoom")
    if zoom == 1:
        return source
    h, w = source.shape[:2]
    dx, dy = round((w - w / zoom) / 2), round((h - h / zoom) / 2)
    return cv.resize(source[dy:h-dy, dx:w-dx], (w, h), interpolation=cv.INTER_LINEAR)


def reference(path: Path) -> np.ndarray:
    """Read an sRGB, EXIF-oriented camera JPEG at comparison scale."""
    with Image.open(path) as im:
        if im.format != "JPEG" or im.mode != "RGB":
            raise ValueError("Expected an RGB camera JPEG")
        if im.getexif().get_ifd(34665).get(40961) != 1:
            raise ValueError("Only explicitly tagged sRGB camera JPEGs are supported")
        im.draft("RGB", (LONG_EDGE, LONG_EDGE))
        thumb = ImageOps.exif_transpose(im)
        pixels = np.asarray(thumb)
    reduced = cv.resize(pixels, _size(pixels.shape, LONG_EDGE), interpolation=cv.INTER_AREA)
    return reduced.astype(np.float32) / 255


def _gray(rgb):
    return cv.cvtColor(np.rint(rgb * 255).astype(np.uint8), cv.COLOR_RGB2GRAY)


def duplicate_key(rgb):
    """128 horizontal and vertical comparisons in a small greyscale thumbnail."""
    small = cv.resize(_gray(rgb), (9, 9), interpolation=cv.INTER_AREA)
    bits = np.concatenate([(small[:8, 1:] > small[:8, :-1]).ravel(),
                           (small[1:, :8] > small[:-1, :8]).ravel()])
    return int.from_bytes(np.packbits(bits).tobytes(), 'big')


def _features(p):
    # Smooth global map from normalized target coordinates to source coordinates.
    x, y = p[..., 0], p[..., 1]
    r2 = x*x + y*y
    return np.stack([np.ones_like(x), x, y, x*r2, y*r2, x*r2*r2, y*r2*r2], axis=-1)


def _matches(source, target):
    sift = cv.SIFT_create(nfeatures=1800, contrastThreshold=0.025)
    a, b = (sift.detectAndCompute(_gray(im), None) for im in (source, target))
    if a[1] is None or b[1] is None or len(a[1]) < 2:
        raise ValueError("Not enough geometry to compare")
    matches = cv.BFMatcher(cv.NORM_L2).knnMatch(b[1], a[1], k=2)
    # One match per feature, with a cap on physical displacement before fitting.
    used = set()
    seen = set()
    pairs = []
    for best, second in sorted(matches, key=lambda mm: mm[0].distance):
        if best.distance >= 0.72 * second.distance or best.trainIdx in used:
            continue
        pt = b[0][best.queryIdx].pt
        base = a[0][best.trainIdx].pt
        cell = (int(pt[0]/12), int(pt[1]/12))
        if cell in seen or np.linalg.norm(np.subtract(pt, base)) > 0.055*LONG_EDGE:
            continue
        seen.add(cell)
        used.add(best.trainIdx)
        pairs.append((pt, base))
    if len(pairs) < 44:
        raise ValueError("Fewer than 44 independent feature matches")
    return np.asarray(pairs, dtype=np.float64)


def align(source, target):
    """Estimate geometry from landmarks only. Hold every fourth match out for QC."""
    a, b, qc, _ = align_inputs(source, target)
    return a, b, qc


def align_inputs(source, target, alternate=None):
    """Apply the original registration to a second decode of the same sensor frame."""
    if alternate is not None and alternate.shape != source.shape:
        raise ValueError("Decoder geometry mismatch")
    h, w = target.shape[:2]
    if abs(source.shape[0] / source.shape[1] * w / h - 1) > 0.022:
        raise ValueError("Orientation or aspect mismatch")
    if max(h, w) != LONG_EDGE:
        raise ValueError("Unexpected reference resolution")
    source = cv.resize(source, (w, h), interpolation=cv.INTER_LINEAR)
    matches = _matches(source, target)
    test = np.arange(len(matches)) % 4 == 0
    pts, sample = matches[:, 0], matches[:, 1]
    center = np.array([(w-1)/2, (h-1)/2])
    scale = LONG_EDGE / 2
    feature = _features((pts-center)/scale)
    keep = ~test
    for threshold in (12., 6., 3., 2.):
        if keep.sum() < 24:
            raise ValueError("Too few inlying landmarks")
        coef = np.linalg.lstsq(feature[keep], (sample-pts)[keep], rcond=None)[0]
        err = np.linalg.norm(pts + feature @ coef - sample, axis=1)
        keep = (~test) & (err < threshold)
    # The last trim can discard points too. Even a perfect holdout on one
    # diagonal leaves the rest of this 2D warp effectively unconstrained.
    if keep.sum() < 24:
        raise ValueError("Too few inlying landmarks after final trim")
    if np.linalg.matrix_rank(feature[keep]) < feature.shape[1]:
        raise ValueError("Insufficient rank for the alignment model")
    hull = cv.convexHull(pts[keep].astype(np.float32))
    if cv.contourArea(hull) < 0.08 * w * h:
        raise ValueError("Too little frame area covered by alignment landmarks")
    span = np.ptp(pts[keep], axis=0) / (w, h)
    inliers = float(np.mean(err[test] < 2))
    if min(span) < 0.48 or inliers < 0.75 or np.median(err[test]) > 0.9:
        raise ValueError("Unreliable alignment on held-back landmarks")

    # Keep the same central field for every photo. Reject maps that use padding or
    # wander outside the small crop and lens differences expected from one capture.
    dx, dy = round(w*0.04), round(h*0.04)
    yy, xx = np.mgrid[dy:h-dy, dx:w-dx].astype(np.float32)
    grid = np.stack([xx, yy], axis=-1)
    offset = _features((grid-center.astype(np.float32))/scale) @ coef.astype(np.float32)
    coords = grid + offset
    if (np.max(np.abs(offset)) > 0.045 * LONG_EDGE or coords.min() < 0 or
            np.any(coords.max(axis=(0,1)) >= (w-1,h-1)) or
            np.max(np.abs(np.diff(offset,axis=0))) > 0.2 or
            np.max(np.abs(np.diff(offset,axis=1))) > 0.2):
        raise ValueError("Excessive geometry correction or padding")
    remapped = cv.remap(source, coords, None, cv.INTER_LINEAR)
    size = (780,520) if w > h else (520,780)
    shrink = lambda a: cv.resize(a, size, interpolation=cv.INTER_AREA).clip(0, 1)
    other = None
    if alternate is not None:
        resized = cv.resize(alternate, (w, h), interpolation=cv.INTER_LINEAR)
        other = shrink(cv.remap(resized, coords, None, cv.INTER_LINEAR))
    return (shrink(remapped), shrink(target[dy:h-dy, dx:w-dx]),
            dict(matches=len(matches), validated=int(test.sum()),
                 median_px=float(np.median(err[test])), within_two_px=inliers), other)


def landmarks(source):
    """Match whole RAF fields across captures even if their selected crops differ."""
    gray = _gray(source)
    points, features = cv.SIFT_create(nfeatures=1200).detectAndCompute(gray, None)
    return np.float32([p.pt for p in points]), features, gray.size


def overlaps(left, right):
    """Flag spatially consistent shared details for conservative fold grouping."""
    x, a, size_a = left
    y, b, size_b = right
    if a is None or b is None or min(len(a), len(b)) < 12:
        return False
    candidates = cv.BFMatcher().knnMatch(a, b, k=2)
    src, dst, keep = set(), set(), []
    for match, second in sorted(candidates, key=lambda pair: pair[0].distance):
        if match.distance >= 0.73 * second.distance:
            continue
        pt, other = x[match.queryIdx], y[match.trainIdx]
        u, v = tuple(pt // 12), tuple(other // 12)
        if u in src or v in dst:
            continue
        src.add(u)
        dst.add(v)
        keep.append((pt, other))
    if len(keep) < 12:
        return False
    p, q = np.float32(keep).transpose(1, 0, 2)
    _, mask = cv.findHomography(p, q, cv.RANSAC, 3.0)
    if mask is None or mask.sum() < 12:
        return False
    return all(cv.contourArea(cv.convexHull(k[mask.ravel() > 0])) >= .015 * size
               for k, size in ((p, size_a), (q, size_b)))
