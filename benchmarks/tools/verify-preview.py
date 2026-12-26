"""Compare the installed wheel and an independently built fuji-preview CLI offline."""
import argparse
from pathlib import Path
import subprocess
import tempfile

import numpy as np
from scipy.interpolate import RegularGridInterpolator

from fujibench.preview import Catalog, HEADER, encode_frame


def verify(binary, raf=None):
    catalog = Catalog.bundled()
    knots = catalog.axis
    # Include the complete grid plus non-knot values, faces, corners and clipped channels.
    rgb = np.stack(np.meshgrid(knots, knots, knots, indexing="ij"), -1).reshape(-1, 33, 3)
    extra = np.random.default_rng(8317).random((128, 33, 3), dtype=np.float32)
    extra[::2, :, 1] = 1
    extra[1::3, :, 0] = 0
    rgb = np.concatenate([rgb, extra])
    if raf:
        from fujibench.preview import decode_camera
        rgb = decode_camera(raf)
    listing = subprocess.check_output([binary, "list"], text=True, timeout=60)
    if listing.splitlines() != [slug + "\t" + name for slug, name in catalog.looks.items()]:
        raise ValueError("Catalog order or label mismatch")
    maximum = 0
    with tempfile.TemporaryDirectory() as work:
        src = Path(work)/"input.fkrgb"
        src.write_bytes(encode_frame(rgb))
        for slug in catalog.looks:
            dst = Path(work)/f"{slug}.fksrgb"
            subprocess.run([binary, "render", slug, src, dst], check=True, timeout=120)
            frame = dst.read_bytes()
            if HEADER.unpack_from(frame) != (b"FKSRG001", rgb.shape[1], rgb.shape[0]):
                raise ValueError("Unexpected Swift output frame")
            actual = np.frombuffer(frame, "<f4", offset=HEADER.size).reshape(rgb.shape)
            expected = catalog.render(rgb, slug)
            if not raf:
                ref = RegularGridInterpolator((knots,)*3, catalog._tables[slug].reshape(33, 33, 33, 3))
                np.testing.assert_allclose(expected, ref(rgb), rtol=0, atol=5e-7, equal_nan=False)
            np.testing.assert_allclose(actual, expected, rtol=0, atol=5e-7, equal_nan=False)
            maximum = max(maximum, float(np.abs(actual-expected).max()))
    print(f"{len(catalog.looks)} looks × {rgb.size // 3:,} pixels, maximum absolute difference {maximum:.3g}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--raf", type=Path, help="Optional local X100VI RAF in place of generated colors")
    args = parser.parse_args()
    verify(args.binary.resolve(strict=True), args.raf)
