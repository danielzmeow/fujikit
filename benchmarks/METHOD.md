# Measuring colour on aligned photographs

The question is how closely a profile maps a **flat region** of a decoded
photograph to the corresponding camera JPEG. The metric works offline on two
aligned images. Report the camera body, look, settings, decoder, number of
independent scenes and exclusions with any result.

## What counts as a sample

1. Supply the same field of view as two finite, floating-point sRGB arrays of
   shape `(height, width, 3)`, encoded in `[0, 1]`. Resolve orientation, crop
   and lens distortion **before** sampling. Check registration against held-out
   landmarks and remove padding. A flat pair can pass every test below even
   when it comes from two different parts of a scene.
2. Place a centred grid of non-overlapping 8 × 8 blocks on the common image.
   Discard partial border strips, putting any extra pixel on the bottom or
   right. At 780 × 520, or its portrait equivalent, there are 6,305 candidate
   blocks. The sampler accepts other resolutions, but changing scale changes
   how much texture survives.
3. Apply the following fixed checks to **each channel of both images**.
   For these checks only, multiply encoded samples by 255 without rounding.

   | Within one block | Required value | Purpose |
   | --- | --- | --- |
   | Every sample | Greater than 1.5 and less than 253.5 | Exclude near-black or near-white channel clipping |
   | Maximum minus minimum | ≤ 20 | Catch isolated outliers |
   | Population standard deviation | ≤ 5 | Reject texture and noise |
   | Largest minus smallest of four 4 × 4 quadrant means | ≤ 6 | Reject shallow edges and gradients |

4. For each surviving block, return the arithmetic mean in **encoded sRGB**
   for each image, in row-major order. Coverage is the surviving count divided
   by the number of complete candidate blocks. With no candidates or no
   survivors, `patches` returns two empty `(0, 3)` arrays and zero coverage.
   Exclude such pairs from summaries and count the exclusions.

This mask is a benchmark choice. It favours smooth, unclipped midtones. A
single channel close to black can remove a saturated colour. The display
thresholds cannot establish whether a sensor site clipped before decoding.
Report coverage per scene so a small or selective sample remains visible.

## What the score means

Call `patches(source, target)` once, before trying any models. Use the same
returned `x` and `y` for every candidate, including the baseline. Never select
samples by model output or by how similar the two colours are.

```python
from fujibench.metrics import errors, patches

x, y, coverage = patches(source, target)
if len(x):
    baseline = errors(x, y)
    candidate = errors(profile.predict(x), y)
```

`errors` converts each sRGB triple to CIELAB with D65 and the 2° observer
using scikit-image. It returns one CIEDE2000 difference per row with unit
parametric weights. With `mono=True` it returns absolute lightness difference
|ΔL*|, which ignores tint. Starting in 0.4, Sepia and recorded nonzero monochrome
tints use a three-channel fit and CIEDE2000. A missing tint tag is assumed
neutral. Older monochrome fits cannot recover a discarded tint. Refit those
looks before comparing versions. Keep the two metrics separate.
Lower is closer. Predictions at zero and one are scored in full.

Keep repeated captures and all edits of a scene together when splitting data.
Compare paired scores scene by scene. Thousands of patches from one sky do
not provide thousands of independent tests. A model applied to a mean colour
can differ from the mean of its pixelwise output. These scores say little
about demosaicing, grain, sharpness, local contrast, extreme colours or the
accuracy of a full-resolution export.

The offline tests use five in-gamut examples from
[Sharma, Wu and Dalal (2005), supplementary CIEDE2000 test data](https://www.hajim.rochester.edu/ece/sites/gsharma/ciede2000/).
The published Lab pairs are converted to sRGB and passed through the scoring
API. This tests the colour-space conversion and the difference calculation
together, to four decimal places.

## Relationship to the X-T4 work

Credit to JackalCOB for [fuji-look-charts at revision 565737b](https://github.com/JackalCOB/fuji-look-charts/tree/565737b500c847f9ba43f5f0f6418fd29259c733)
and the [original X-T4 study](https://github.com/storytold/lightcraft/issues/380#issuecomment-6164141153).
The study motivated the 8 × 8 comparison scale and perceptual metric. This
sampler is an independent implementation. Its thresholds are our own.

The study trained on synthetic charts rendered by a physical X-T4. Its
[sensor proxy](https://github.com/JackalCOB/fuji-look-charts/blob/565737b500c847f9ba43f5f0f6418fd29259c733/analysis/sensor_proxy.py)
averages 6 × 6 X-Trans cells in camera RGB, uses lens tables for geometry and
corner gain, and can flag clipped sensor samples. Its
[colour metrics](https://github.com/JackalCOB/fuji-look-charts/blob/565737b500c847f9ba43f5f0f6418fd29259c733/analysis/colour_metrics.py)
include a separate CIEDE2000 implementation. Here the inputs are already
developed to sRGB. Some distinctions between raw colours may already be lost.

The [later LightCraft evaluation](https://github.com/storytold/lightcraft/pull/2445)
reports medians of 0.51–0.60 ΔE2000 across nine colour looks on 292 sealed
test photos, separate from 489 validation photos. Those are the authors'
figures for their X-T4 pipeline and private photo sets. Different training
data, rendering, masks and scenes preclude a direct ranking. They provide
neither a pass threshold here nor evidence for other bodies or recipes.

## Reproducing an evaluation

The demo bypasses file discovery, RAW conversion, grouping and registration. The real-file path uses these steps.

1. Match original RAFs and re-developed JPEGs by recorded camera identity, firmware, timestamp including subseconds, image counter, exposure and orientation. Hash both files. Deduplicate identical copies and drop ambiguous matches. The serial stays in memory. Separate recorded recipe settings before fitting. See [the exact tags](fujibench/discover.py).
2. Decode with LibRaw via rawpy at half size, using camera white balance, linear sRGB output and no auto-brightening. Resize the linear result to a 1200 px long edge, then apply the sRGB transfer function. Normalize JPEG orientation. Use only explicitly tagged sRGB references. Apply any recorded centered digital zoom to the decoded input before alignment.
3. Group adjacent captures up to 60 seconds apart transitively across looks. Merge groups when the uncropped RAW thumbnails differ by at most six of 128 gradient bits, or when SIFT features support a shared view. Require 12 distinct matched cell pairs fitting a homography within 3 px, covering at least 1.5% of each frame by convex hull. Test both directions. This heuristic can merge unrelated shots and miss repeated subjects. Check groups against known scene boundaries. Held-out groups from one outing remain an exploratory comparison.
4. For each pair, match SIFT landmarks on the two images. Reserve every fourth match for geometry validation. Fit a smooth displacement as a function of position and radius. Reject insufficient support, folds, padding, excessive correction, median validation residual above 0.9 px or fewer than 75% of validation matches within 2 px. Retain the central 92% along each axis and resize to 780 × 520 or its portrait equivalent. See [geometry checks](fujibench/imaging.py). Reference-dependent registration is for measurement only.
5. Freeze the patch mask above. Drop pairs with fewer than 32 patches or less than 1% coverage. In each training group take evenly spaced samples in row order from each photo, up to 2,000 per frame or the smallest count in the group. Give each group equal initial weight. Use **all** eligible patches for evaluation.
6. For each look, hold out one entire group at a time. Score decoded RGB, [robust affine correction](fujibench/model.py), [affine plus monotone channel curves](fujibench/curves.py) and a regularized 9³ trilinear LUT. Model docstrings specify weights and penalties. Never train on the held-out group. Fit the saved LUT on all eligible groups only after scoring.
7. Report the median of the individual photo medians and their 95th percentile for the LUT. Also record the median within each group and the median of those medians. These can diverge when one burst supplies many frames. With `--report`, transform aligned pixels individually, average both prediction and reference on **every** complete 8 × 8 block, and score the means. The additional fields `all_blocks` and `p90_blocks` are the medians across photos of their respective 50th and 90th percentiles. This stress test retains clipped and textured areas. It still excludes the border and reduces spatial detail.

Keep the same decoder and versions when comparing runs. Use a separate untouched shoot after selecting a model. Neither a cross-validation score nor a visual match on a single shoot establishes equivalence to the X-Processor.

## Comparing input color spaces

`fujibench compare` asks a narrow question. If the same fitter gets camera RGB instead of sRGB, does it better predict a held-out render? The second LibRaw decode changes only [the output color space](https://letmaik.github.io/rawpy/api/rawpy.Params.html). Both inputs have already undergone interpolation, white balance, scaling, highlight handling and resizing. Both use the same nonlinear encoding. The camera channels retain camera primaries. Their numerical values are **inputs** to an estimator. Only the predicted sRGB outputs and references enter the perceptual metric.

* Compute fingerprints, matches, geometry and acceptance decisions **once** using the original sRGB path. Warp the second decode with the same coordinates. Compute the flat mask from the original sRGB/reference pair and pass the matching camera values through that mask without additional exclusions. Malformed secondary decodes stop the experiment.
* Keep the grouping, training rows, weights and model hyperparameters fixed. For each held-out group fit separate tables with the same regularization. Discard both after scoring. The same numeric prior may favor one representation. The test measures this specific substitution, without optimizing a new estimator for camera primaries.
* For each photo, `srgb` and `camera` measure flat-patch median errors. `difference` is the camera RGB score minus the sRGB score. Medians of differences can differ from differences of medians. In the win counts, gaps within 1e-8 count as ties. Inspect `folds` and `group_median` to assess the influence of a large group.
* The flat mask omits areas clipped by the original sRGB decode. Compare the additional `*_all` and `*_p90` measures, which use every complete aligned block after pixelwise prediction, including edges and clipped regions. Even these tests cannot recover clipped sensor detail or measure full-resolution texture.

The comparison uses the same reference-dependent geometry as the regular benchmark. A second shoot with new subjects and light is necessary for stronger evidence. The [synthetic rehearsal](CHARTS.md) is a separate check of sampling and fitting code.
