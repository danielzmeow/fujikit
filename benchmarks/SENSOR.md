# Test an X100VI sensor layout without connecting a camera

Can we put a known RGB grid into an X-Trans mosaic, then recover each value after decoding the file? This experiment answers that question for **one public sample**. It checks the inputs to a future calibration experiment. It cannot tell us what any film simulation will look like.

[View the seven decoded test pages](https://maam00.github.io/fujikit/sensor.html) without installing software or downloading a photograph.

The tool accepts only [raw.pixls.us](https://raw.pixls.us/) sample **7300**, an X100VI uncompressed 14-bit RAF recorded with firmware 1.01. The [sample catalog](https://raw.pixls.us/json/getrepository.php) lists this file under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). The [published checksum list](https://raw.pixls.us/data/filelist.sha256) identifies it as `Fujifilm/X100VI/DSCF0074.RAF`. The source file is a separate download. The package and tests contain no photographs.

## Run locally

Use an environment with [FujiBench installed](README.md). Choose a new directory outside version control. Only the explicit download below needs the network. The sensor command uses local files and requires neither USB nor ExifTool.

```sh
work="$(mktemp -d)"
curl -fL 'https://raw.pixls.us/data/Fujifilm/X100VI/DSCF0074.RAF' -o "$work/7300.RAF"
fujibench sensor --donor "$work/7300.RAF" --out "$work/run"
```

Open `$work/run/readback.html`. The diagrams come from the new mosaic with a display curve applied to its camera channels. They show shape, location and ordering. They are unsuitable for judging real-world color. The embedded thumbnail in the RAF still shows the original photograph and is never used for measurements.

| Output | Purpose |
| --- | --- |
| `summary.json` | Decoder versions, exact value counts, per-page hashes, maximum center errors and repeatability. Written last after the checks finish. |
| `measurements.json` | Full-sensor boxes, channel codes, nominal linear values, measured medians and per-patch errors. |
| `readback.html` | Standalone visual check of all seven pages, with no external resources. |

### Optional second decoder on macOS

From the `benchmarks` directory of this release, run the following in the same shell. This requires the Swift toolchain and support for X100VI RAW decoding in Core Image.

```sh
fujibench sensor --donor "$work/7300.RAF" --out "$work/retained" --keep-fixtures
swift tools/verify-apple.swift "$work/retained"
```

The standalone Swift script requires Core Image RAW decoder v8. It checks the pinned container prefix and seven file hashes, verifies the corner patterns, and identifies repeated grid colors by nearest rendered RGB. Seven distinct full RAW renders must share the same embedded preview. These assertions test placement on a second processing path. They do not establish the accuracy of the decoded color.

The seven private `.raf.fixture` files occupy about 613 MB total. They preserve the donor's preview, metadata and sensor margins. Keep them local and separate from photo libraries and camera input folders. Their suffix deliberately keeps them out of ordinary RAF folder scans. **Do not send them to a camera.** The Apple check is an offline decoder diagnostic. Output processing can vary with macOS and can clip bright tones.

## How the input is built

* The command requires an 87,583,744-byte regular file with SHA-256 `8e5e4d8d2e0a865ca79b3d40734b6abc2f4b00281afea8b9bd3d8c29808f2fb3`. A different RAF, even from another X100VI, fails before any copy is created. Other files may have different offsets, compression, black levels, white balance or color filter phases.
* The first 5,777,920 bytes remain unchanged. The rest of this exact file holds 7,872 × 5,196 little-endian 16-bit words. The original mosaic matches LibRaw's raw plane directly. The decoder-visible rectangle is [0, 6, 7752, 5184) in unrotated sensor pixels. This differs from the camera JPEG crop. All patches fit inside [96, 78, 7656, 5118).
* Use a fresh background on the visible rectangle. Align the corners of every patch and sample to 6 × 6 X-Trans tiles. The [RawSpeed camera definitions](https://github.com/darktable-org/rawspeed/blob/develop/data/cameras.xml) and [sample metadata](https://raw.pixls.us/getfile.php/7300/exif/DSCF0074.RAF.exif.txt) provide points of comparison. The phase and levels in the implementation were checked against this file.
* Pilot inputs are normalized linear camera RGB. Color pages reuse the [digital chart plan](CHARTS.md) as a sampling grid, using the inverse sRGB transfer function to space levels along camera axes. These values do not specify sRGB primaries or reproduce a colorimetric target.
* For each linear input channel `v`, the sensor code is `1023 + round(v × 0.90 × (16383 − 1023) × 302 / gain)`. The recorded RGB gains are [682, 302, 448]. The 90% ceiling leaves nominal headroom after white balance. There is no simulated grain, lens shading or sensor noise.

## What gets checked

| Page | Purpose |
| --- | --- |
| Geometry | Asymmetric corner counts, axis marks and three channel controls distinguish orientation and channel order. |
| Flat | Twenty-five sites on a constant neutral field test position dependence. |
| Tone and edges | Four opposed 21-step ramps and touching horizontal and vertical edges test tone order and the extent of transitions. |
| Two training and two holdout grids | Verify placement of 729 training colors and 512 disjoint intermediate colors. Reposition each color and repeat neutral and edge controls. |

1. **Exact mosaic.** Reopen each file with LibRaw and compare every decoded sensor value, including margins. Check the color filter phase at every site and validate every patch against its declared RGB codes, independently of the writer. Any mismatch stops the run.
2. **Linear decoding.** Apply the recorded white balance with no output color matrix, auto-brightening or rotation. In the half-size image, compare the median of each channel inside the sampling box with the value predicted from its integer code. Report absolute errors in normalized units. Multiply by 65,535 for 16-bit steps. No target-derived correction or pass threshold is fitted.
3. **Position sensitivity.** Compare repeated color measurements across positions and pages. `max_linear_range` is the largest per-channel range among repeated samples. A small value establishes repeatability under this decoder only.

The default run uses one temporary fixture at a time. Use a fresh output directory for every run. Only a completed `summary.json` represents a successful exercise.

## What still requires hardware

[JackalCOB's fuji-look-charts](https://github.com/JackalCOB/fuji-look-charts) describes how to measure an X-T4 with its own processor. This implementation uses an independently measured X100VI layout and a different grid. No X-T4 calibration constants or precomputed Fujifilm looks are included.

[Fujifilm's X RAW Studio guide](https://www.fujifilm-x.com/en-au/stories/fujifilm-x-raw-studio-features-users-guide/) calls for the same camera model. Begin any future hardware assessment with an unchanged, ordinary RAF. A matching model and successful software decode cannot establish acceptance of a modified container. Before attributing colors to the camera, measure its actual crop and distortion, edge spread, corner gain, repeated conversion variance and returned settings. Use a separate shoot for validation.
