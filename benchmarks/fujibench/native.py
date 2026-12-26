"""Paired input experiment. Change only LibRaw's output color space."""
from pathlib import Path

import cv2 as cv
import numpy as np
import rawpy

from .imaging import LONG_EDGE, _size

DECODER = "libraw-half-as-shot-linear-native-v1"


def decode_native(path: Path) -> np.ndarray:
    """Return uncropped camera RGB, with the same encoding and geometry as imaging.decode.

    LibRaw applies as-shot white balance and skips the camera-to-sRGB matrix.
    Keep its default scaling and highlight clipping for parity with the baseline.
    The sRGB transfer curve below encodes camera channels, not sRGB primaries.
    Any fitted transform requires this same input representation.
    """
    with rawpy.imread(str(path)) as raw:
        if raw.num_colors != 3 or not raw.color_desc.startswith(b"RGB"):
            raise ValueError("Expected three camera RGB channels")
        wb = np.asarray(raw.camera_whitebalance, dtype=np.float64)
        # LibRaw can fall back to automatic WB for a missing camera multiplier.
        # The fourth slot can be zero on a three-channel sensor.
        if wb.ndim != 1 or wb.size < 3 or not np.all(np.isfinite(wb[:3]) & (wb[:3] > 1e-5)):
            raise ValueError("Missing or invalid as-shot white balance")
        pixels = raw.postprocess(
            half_size=True, use_camera_wb=True, use_auto_wb=False,
            no_auto_bright=True, gamma=(1, 1), output_bps=16,
            output_color=rawpy.ColorSpace.raw,
        )
    if pixels.dtype != np.uint16 or pixels.ndim != 3 or pixels.shape[2] != 3 or not pixels.size:
        raise ValueError("Expected a 16-bit camera RGB image")
    reduced = cv.resize(pixels, _size(pixels.shape, LONG_EDGE), interpolation=cv.INTER_AREA)
    linear = reduced.astype(np.float32) / 65535
    return np.where(linear <= 0.0031308, 12.92 * linear,
                    1.055 * linear ** (1 / 2.4) - 0.055).clip(0, 1)
