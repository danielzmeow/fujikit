"""Direct interpolation of X100VI patch measurements on linear camera RGB."""
import hashlib
from importlib.resources import files
import json
from pathlib import Path
import struct

import cv2 as cv
import numpy as np
import rawpy

from .imaging import LONG_EDGE, _size

MANIFEST = "825142a3bc42e33cd096f528e406bd188f2ba0a03e5ca0375b4f2872bb9fa80d"
HEADER = struct.Struct("<8sII")
DECODER = "libraw-half-x100vi-linear-as-shot-fixed-white-v1"


def _validate(rgb):
    if (not isinstance(rgb, np.ndarray) or rgb.ndim != 3 or rgb.shape[-1] != 3
            or rgb.dtype.kind != "f" or max(rgb.shape[:2]) > 16_384 or not 0 < rgb.size <= 12_000_000 * 3
            or not (rgb.min() >= 0 and rgb.max() <= 1)):
        raise ValueError("Expected up to 12 million pixels of finite H×W×3 linear camera RGB in [0,1]")


class Catalog:
    """Read-only lookup using the original unevenly spaced input knots."""

    @classmethod
    def bundled(cls):
        root = files("fujibench").joinpath("data")
        return cls(root.joinpath("tables.json").read_bytes(), root.joinpath("tables.bin").read_bytes())

    def __init__(self, manifest: bytes, payload: bytes):
        if hashlib.sha256(manifest).hexdigest() != MANIFEST:
            raise ValueError("Unexpected X100VI manifest")
        info = json.loads(manifest)
        if hashlib.sha256(payload).hexdigest() != info["sha256"]:
            raise ValueError("Unexpected X100VI tables")
        self.digest = info["sha256"]
        self.looks = {row["id"]: row["name"] for row in info["looks"]}
        magic, n, count = HEADER.unpack_from(payload)
        if (magic, n, count) != (b"FKLUT001", 33, len(self.looks)):
            raise ValueError("Unsupported measurement format")
        data = np.frombuffer(payload, dtype="<f4", offset=HEADER.size)
        self.axis = data[:n]
        self._tables = dict(zip(self.looks, data[n:].reshape(count, n**3, 3), strict=True))

    def render(self, rgb: np.ndarray, slug: str) -> np.ndarray:
        """Return encoded sRGB for a WB-normalized camera frame. Never pass JPEG RGB."""
        if slug not in self._tables:
            raise ValueError("Unknown simulation. Run fujibench looks")
        _validate(rgb)
        table = self._tables[slug]
        result = np.empty(rgb.shape, dtype=np.float32)
        flat, output = rgb.reshape(-1, 3), result.reshape(-1, 3)
        n = len(self.axis)
        step = 65536
        for start in range(0, len(flat), step):
            pixels = np.asarray(flat[start:start+step], dtype=np.float32)
            low = np.searchsorted(self.axis, pixels, side="right").clip(1, n-1) - 1
            f = (pixels - self.axis[low]) / (self.axis[low+1] - self.axis[low])
            i = (low[:, 0] * n + low[:, 1]) * n + low[:, 2]

            def mix(a, b, c):
                return a + f[:, c:c+1] * (b - a)

            def plane(j):
                return mix(mix(table[j], table[j+1], 2),
                           mix(table[j+n], table[j+n+1], 2), 1)

            output[start:start+step] = mix(plane(i), plane(i+n*n), 0)
        return result.clip(0, 1, out=result)


def decode_camera(path: Path, long_edge: int = LONG_EDGE) -> np.ndarray:
    """Decode uncropped X100VI sensor RGB. WB once, fixed white, no film curve."""
    if not 128 <= long_edge <= 4096:
        raise ValueError("Choose a long edge of 128–4096 pixels")
    if path.suffix.lower() != ".raf" or path.is_symlink() or not path.is_file():
        raise ValueError("Expected a regular X100VI RAF")
    with path.open("rb") as stream:
        header = stream.read(60)
    if header[:16] != b"FUJIFILMCCD-RAW " or header[28:60].rstrip(b"\0 ") != b"X100VI":
        raise ValueError("Expected an X100VI RAF header")
    try:
        with rawpy.imread(str(path)) as raw:
            wb = np.asarray(raw.camera_whitebalance, dtype=np.float64)
            if (raw.num_colors != 3 or not raw.color_desc.startswith(b"RGB")
                    or wb.ndim != 1 or wb.size < 3
                    or not np.all(np.isfinite(wb[:3]) & (wb[:3] > 1e-5))):
                raise ValueError("Missing RGB channels or invalid as-shot white balance")
            pixels = raw.postprocess(
                half_size=True, use_camera_wb=True, use_auto_wb=False,
                no_auto_bright=True, adjust_maximum_thr=0, output_bps=16,
                gamma=(1, 1), output_color=rawpy.ColorSpace.raw,
            )
    except rawpy.LibRawError:
        raise ValueError("Could not decode the X100VI sensor image") from None
    if pixels.dtype != np.uint16 or pixels.ndim != 3 or pixels.shape[2] != 3 or not pixels.size:
        raise ValueError("Expected a 16-bit RGB sensor decode")
    if max(pixels.shape) > long_edge:
        pixels = cv.resize(pixels, _size(pixels.shape, long_edge), interpolation=cv.INTER_AREA)
    return pixels.astype(np.float32) / 65535


def encode_frame(rgb: np.ndarray) -> bytes:
    """Pack a bounded camera RGB buffer for the native Swift renderer."""
    _validate(rgb)
    h, w, _ = rgb.shape
    return HEADER.pack(b"FKCAM001", w, h) + rgb.astype("<f4", copy=False).tobytes()
