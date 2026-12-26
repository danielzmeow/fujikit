"""Rebuild the optional preview resources offline from the pinned RAWmakase NPZ."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import struct

import numpy as np
from scipy.interpolate import RegularGridInterpolator
from skimage.color import deltaE_ciede2000, rgb2lab

SOURCE = "9bf99495d63ccfad6513bc287438b666caa4c7544b0cd6c672fbf655e2a1646b"
COMMIT = "68c051c991102486a850ef1a07ccd40e4c30326a"
N = 33
NAMES = ["Provia", "Velvia", "Astia", "Pro Neg. Hi", "Pro Neg. Std",
         "Monochrome", "Monochrome + Ye", "Monochrome + R", "Monochrome + G",
         "Sepia", "Classic Chrome", "Acros", "Acros + Ye", "Acros + R", "Acros + G",
         "Eterna", "Classic Neg.", "Eterna Bleach Bypass", "Nostalgic Neg.", "Reala Ace"]


def convert(data):
    if hashlib.sha256(data).hexdigest() != SOURCE:
        raise ValueError("Expected the pinned, unmodified X100VI lattice")
    errors = []
    swapped = []
    with np.load(io.BytesIO(data), allow_pickle=False) as a:
        levels, kind, probes = a["levels"], a["kind"], a["references"]
        valid = np.flatnonzero(kind >= 0)
        idx = valid[np.argsort(kind[valid])]
        if not (np.array_equal(kind[idx], np.arange(N**3))
                and np.allclose(levels, (np.arange(N)/(N-1))**2.2)
                and all(np.count_nonzero(kind == -i) == 48 for i in range(1, 8))):
            raise ValueError("Unexpected coordinates or repeated controls")
        looks = [dict(id=slug, name=name) for slug, name in zip(a.files[4:], NAMES, strict=True)]
        out = bytearray(struct.pack("<8sII", b"FKLUT001", N, len(looks)))
        out.extend(levels.astype("<f4").tobytes())
        for look in looks:
            samples = a[look["id"]]
            grid = samples[idx].reshape(N, N, N, 3).astype(float) / (256*255)
            if not (0 <= grid.min() and grid.max() <= 1):
                raise ValueError("Invalid JPEG sample")
            out.extend(grid.astype("<f4").tobytes())
            interp = RegularGridInterpolator((levels,)*3, grid)
            refs = np.array([samples[kind == -i].mean(0) for i in range(1, 8)]) / (256*255)
            errors.extend(deltaE_ciede2000(rgb2lab(interp(probes)), rgb2lab(refs)))
            swapped.extend(deltaE_ciede2000(rgb2lab(interp(probes[:, ::-1])), rgb2lab(refs)))
    if np.median(errors) > 0.2 or np.percentile(errors, 95) > 1.5 or np.median(swapped) < 1:
        raise ValueError("Repeated controls or axis-swap check failed")
    digest = hashlib.sha256(out).hexdigest()
    meta = dict(format="FKLUT001", model="X100VI", input="linear-camera-rgb-v1",
                output="srgb-v1", looks=looks, sha256=digest, grid=N,
                source=f"https://github.com/pch/rawmakase/blob/{COMMIT}/scripts/film-looks/x100vi/lattice.npz",
                sourceSHA256=SOURCE, license="MIT", firmware="1.32", iso=125,
                dynamicRange=100, whiteBalance="Auto, unshifted")
    print(f"140 repeated controls, median ΔE00 {np.median(errors):.3f}, "
          f"95th percentile {np.percentile(errors, 95):.3f}, SHA256 {digest}")
    return {"tables.bin": bytes(out), "tables.json": (json.dumps(meta, indent=2) + "\n").encode()}


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("source", type=Path)
    p.add_argument("--out", type=Path, help="Write to a new folder. Default verifies the checkout.")
    args = p.parse_args()
    artifacts = convert(args.source.read_bytes())
    if args.out is not None:
        args.out.mkdir(mode=0o700)
        for name, payload in artifacts.items():
            (args.out / name).write_bytes(payload)
    else:
        for name, payload in artifacts.items():
            if (Path(__file__).resolve().parents[1]/"fujibench/data"/name).read_bytes() != payload:
                raise SystemExit(f"Mismatch for {name}")
        print("Bundled tables match")
