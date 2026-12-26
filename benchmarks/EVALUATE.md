# Check measured X100VI previews

Two offline checks answer different questions. The public control tests a
fixed Provia preview against a camera JPEG. The paired benchmark asks how
well a neutral film simulation transfers to a custom recipe and whether a
correction learned on other scenes helps. Neither command connects to a
camera, downloads files or changes the originals.

Use the [FujiBench installation instructions](README.md), a private working
folder and a **new** output directory for each command. By default both produce only
`summary.json`. Keep reports local. They include settings, counts and error
statistics. They omit source paths and photographs.

## Check one public file without fitting

Obtain **uncompressed** X100VI sample 7300 from the
[raw.pixls.us repository](https://raw.pixls.us/). Check the
[public metadata](https://raw.pixls.us/getfile.php/7300/exif/DSCF0074.RAF.exif.txt).
Use the unchanged RAF. The command verifies its SHA-256 before decoding.

```sh
fujibench control /path/to/7300.RAF --out ./provia-check
```

The hash is `8e5e4d8d2e0a865ca79b3d40734b6abc2f4b00281afea8b9bd3d8c29808f2fb3`.
A generated chart, a renamed alternative capture or a re-encoded RAW fails.

This ISO 125, DR100 frame uses Provia, Auto WB and zero WB shift. The
reference is its embedded 4416 × 2944 JPEG, oriented using EXIF. The control
compares LibRaw's uncorrected sRGB decode (`base`) and the bundled Provia
lookup (`measured`). Only the geometric registration uses the reference.
No color fit, white balance search or exposure adjustment is learned from it.

The file records firmware 1.01, normal sharpening and lens modulation
optimization on. The [source measurements](https://github.com/pch/rawmakase/blob/68c051c991102486a850ef1a07ccd40e4c30326a/scripts/film-looks/README.md#x100vi-capture)
used firmware 1.32. Their [neutral settings](https://github.com/pch/rawmakase/blob/68c051c991102486a850ef1a07ccd40e4c30326a/scripts/film-looks/fujiptp.py#L337-L360)
set sharpness to −4 and turned lens modulation optimization off. A single
photograph with these differences can catch a channel ordering, encoding or
registration mistake. It cannot establish accuracy for other scenes or looks.

Add `--gallery` to `control` to generate the [interactive comparison](https://maam00.github.io/fujikit/looks/).
The camera image is a reduced, trimmed view of the embedded JPEG. All 20 other images
are software predictions. The camera JPEG contributes geometry only. There is no
color fitting or exposure tuning in this command.

## Compare against your camera-developed JPEGs

Start with an inventory from [discovery](README.md). Keep different firmware
versions in separate runs. Pair original RAFs with the camera's full-size,
re-developed sRGB JPEGs. The inventory and EXIF metadata are verified again.

```sh
fujibench evaluate-looks ./inventory.json --out ./recipe-check
```

The benchmark matches the simulation using the exact FujiFilm FilmMode or
monochrome Saturation tag. The look's filename has no effect. See `skipped`
for unknown simulations or too few independent groups and `rejections`
for excluded photos. At least three usable capture groups per look are
required. If no look qualifies, the command saves the exclusions and fails.

| Field | Prediction in the paired benchmark | Uses other scenes from the same recipe |
| --- | --- | --- |
| `base` | Standard learned 9³ lookup from LibRaw sRGB to the target | Yes |
| `measured` | Fixed 33³ lattice from white-balanced linear camera RGB to sRGB | No |
| `adjusted` | Same 9³ learner as `base`, applied to the fixed preview's sRGB | Yes |

**Read the settings first.** `status` reports `recipe-mismatch` if a recorded
setting differs from the observable neutral controls. `differences` lists
those tags, including WB shift, grain or tone changes. `missing` lists absent
fields. Even `recorded-settings-match` leaves actual WB gains, illumination,
lens corrections and unrecorded processing uncertain. Compare `firmware`
with `lattice_firmware` separately. Monochrome JPEGs can retain inactive
color settings. Differences in those tags alone do not prove a visible change.

## How to interpret the numbers

The [measurement rules](METHOD.md) for eligibility, alignment, grouping and
flat areas stay fixed. Both RAW decodes share the original sRGB landmarks,
crop and mask. The camera input uses as-shot white balance once and a fixed
white level. The lookup interpolates at the recorded, unevenly spaced
**linear** knots. Its output is already encoded sRGB. No additional display
curve or camera matrix is applied.

For each paired fold, both fitted models exclude the entire held group,
including related frames. Each uses identical training indices and target
colors, with equal initial group weight. The measured preview is fixed
throughout. Separate looks never share fitted corrections.

* Lower errors are better. Color uses CIEDE2000. Untinted monochrome uses absolute
  L* differences. Sepia and recorded nonzero monochrome tints use CIEDE2000.
  Missing tint tags are assumed neutral.
* Unsuffixed scores predict from the means of qualifying flat 8 × 8 blocks.
  Check `coverage` for the fraction of complete blocks that qualified.
* `_all` predicts on aligned pixels first and compares all complete block
  means, including texture and clipping. `_p90` is the 90th percentile of
  these block errors. Nonlinear interpolation and averaging can change
  results when their order changes.
* Each photo contributes its median error or its own 90th percentile.
  Paired summaries report the median across photos. `group_median` instead
  gives each held group equal weight. `adjusted_wins` counts photos where
  the adjusted flat error beats the paired baseline by more than 1e−8.
  A majority of wins and a higher median error can coexist.
* Inspect `folds`, group counts and exclusions before choosing a model.
  If one burst dominates or the two weightings disagree, collect more
  independent scenes before drawing conclusions. Check the final choice
  on additional photographs kept out of all model selection.

These scores cover flat colors and downsampled spatial averages. They do
not test full-resolution detail, grain structure or perceptual preference.

## Save an optional recipe correction

```sh
fujibench evaluate-looks ./inventory.json --out ./trial --report --fit
fujibench preview ./trial/classic-chrome.correction.json new.RAF --out chrome.jpg
```

`--report` creates a private `comparisons.html` with the original learned model,
the fixed table, the corrected preview and the camera JPEG. Both learned columns
exclude the whole group shown. Use the actual generated look ID from `summary.json`.
`--fit` fits each eligible correction on all its data **after** scoring. It saves
a `*.correction.json` file with the table digest, decoder version, firmware and
recipe settings. Choose one profile per look. The scores never select a winner
for you. A correction can make a result worse.

`preview`, `sheet` and `check` accept the correction alongside ordinary profiles.
Each input stage decodes once per RAF. An sRGB profile and a camera correction
use different inputs. Feeding an sRGB image to either camera table is invalid.
To score the saved profile, run [the frozen check](README.md) on new pairs and
pass the original training inventory. It rejects repeated source or target hashes.
A different hash alone cannot establish scene independence. For a Swift app,
see [FrozenCorrection](../PreviewKit/README.md#apply-a-fitted-recipe-correction).

To investigate residual brightness near the corners, run the optional
[shading experiment](SHADING.md). It does not change previews or fit settings
to your pictures.
