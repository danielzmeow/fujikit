# X100VI measurement provenance

[RAWmakase contributors](https://github.com/pch/rawmakase/pull/1458) measured
35,937 patches for each of 20 simulations on an X100VI running firmware 1.32.
The template was an ISO 125 Provia RAF, DR100, with unshifted Auto WB.
[Read their capture notes](https://github.com/pch/rawmakase/blob/68c051c991102486a850ef1a07ccd40e4c30326a/scripts/film-looks/README.md#x100vi-capture)
and retain the [MIT notice](../PreviewKit/Sources/FujiPreviewKit/Resources/NOTICE.txt)
when redistributing these tables.

FujiBench reads the measured averages directly. It does not run the upstream
profile fitter or use its adjustments for a different processing pipeline.
The RAW decoder uses LibRaw with as-shot WB, linear camera channels, half-size
reconstruction, fixed maximum and automatic brightening disabled. The WB
multipliers of the original measurement template are never applied again.
Each pixel interpolates the eight surrounding samples in linear input coordinates.
The normalized result is already encoded sRGB.

The tables can model a camera's response to uniform colors under the measurement
conditions. They cannot model local operations such as texture, sharpening,
noise reduction, grain, lens shading, or highlight reconstruction. Feeding a
JPEG, a display RGB image or a different camera's RAW into the lookup invalidates
the result. Use the [public reference check](EVALUATE.md) to compare on a real frame.

## Rebuild and verify

Run from a full checkout on macOS or Linux. The Python source tree links to the
Swift package's resources. The [released wheel](https://github.com/maam00/fujikit/releases/tag/bench-v0.5.0)
includes independent files and needs no checkout. Both renderers work offline.
Only the explicit source download below needs network access.

```sh
cd benchmarks
work="$(mktemp -d)"
curl -fL https://raw.githubusercontent.com/pch/rawmakase/68c051c991102486a850ef1a07ccd40e4c30326a/scripts/film-looks/x100vi/lattice.npz -o "$work/lattice.npz"
python tools/build-tables.py "$work/lattice.npz"
swift build --package-path ../PreviewKit -c release
python tools/verify-preview.py ../PreviewKit/.build/release/fuji-preview
```

The [builder](tools/build-tables.py) checks the source SHA-256 before opening the
NPZ without pickle. It sorts by nonnegative patch ID, requires exactly one of
each, and excludes 48 replicates of each of seven control colors. It divides
the mean JPEG levels by 256 × 255. The RGB axis has 33 knots at
`(i / 32) ** 2.2`. Red varies slowest and blue fastest. The builder checks
all 140 simulation/control combinations, including a swapped-channel negative
control. These repeat measurements check interpolation and ordering, not
independent photo accuracy. Default mode compares the resulting resources
byte for byte. Use `--out NEW_FOLDER` to create a separate copy.

The [parity test](tools/verify-preview.py) compares both renderers and a SciPy
reference at every measured node and 4,224 generated intermediate or boundary
points per look. A difference above 0.0000005 in any normalized channel fails.
Pass `--raf path/to/file.RAF` for a separate local check on image pixels.
[Binary format and Swift API](../PreviewKit/README.md#interchange).
