# Rehearse a color chart without a camera

After installing [FujiBench](README.md), choose a new directory with an existing parent.

```sh
python -m fujibench charts --out ./chart-plan
```

The command needs no photographs or network. It creates an owner-only directory on
macOS and Linux and refuses to reuse an existing destination. Open
`synthetic-train-a.png` and `synthetic-train-b.png` side by side to see the same
colors in different places. The two `synthetic-holdout-*.png` pages use entirely
different test colors. The gray ladders and touching pairs are shared controls.

**This is a digital rehearsal.** The RGB values describe encoded sRGB pixels.
They cannot stand in for X100VI sensor readings. Photographing a display or a
print would add its own color response, illumination and optics. The command
generates no RAF, sends nothing to a camera and produces no measured look.

## What gets tested

| Role | Unique RGB values | Placement |
| --- | ---: | --- |
| Train | 729 | All combinations of nine channel levels including black and white |
| Holdout | 512 | All combinations of the eight rounded-down midpoints between training levels |
| Neutral | 16 | Each gray appears on the left, in the middle and on the right of each page |
| Edge | 6 | Three pairs touch along both axes on each page |

Each train or holdout color occurs twice, on opposite halves of its two pages.
A second placement tests position and neighborhood sensitivity. It adds no
independent color example. Controls have their own RGB values and are excluded
from both splits. The holdout tests interpolation inside this grid. It says
nothing about performance on unseen scenes.

The planner reopens `manifest.json` and the four PNGs. In every sampling box
it checks each channel's minimum and maximum against the requested value.
One changed pixel in a sampled center fails the check. A clean run verifies
2,722 placements, including 1,459 repeats across the 1,263 distinct colors.
This verifies file output and center extraction only. No color accuracy
threshold follows from this check.

The CLI also writes `summary.json`. Its separate numerical test applies a
fixed [channel mix and S-curve](fujibench/rehearsal.py) to the synthetic
colors. A lookup table fits the 729 training pairs once. On the 512 held-out
colors, `uncorrected` and `fitted` give median CIEDE2000 errors before and
after the fit. `p95` gives the 95th percentile of the fitted errors. These
numbers test recovery of a known equation. They cannot estimate the error
on an actual Fujifilm look.

## Use the split in a synthetic test

```python
import json
from pathlib import Path
import numpy as np
from fujibench.charts import samples

manifest = json.loads(Path("chart-plan/manifest.json").read_text())
train = np.asarray(samples(manifest, "train"), dtype=float) / 255
holdout = np.asarray(samples(manifest, "holdout"), dtype=float) / 255
assert train.shape == (729, 3) and holdout.shape == (512, 3)
```

`samples` checks the complete, fixed v1 design, including all controls, repeats,
split assignments and coordinates. It returns one 8-bit RGB tuple per
`sample_id` in ID order. Fit only on `train`. Decide the model and parameters
before inspecting holdout errors. Keep synthetic targets separate from
measurements.

## Read the layout

The manifest format is `fujibench.charts.v1`. Each entry in `pages` names its
`preview`, `split` and `placement` (a or b). A patch's `id` identifies one
location. Its `sample_id` follows the color across locations. Use `role` to
distinguish controls on a page from the page's train or holdout patches.

The 2160 × 1440 previews have 36 columns and 22 active rows of 60-pixel
cells between two 60-pixel label bands. Indices start at zero. `patch` and
`sample` are pixel boxes relative to the top-left of the **whole PNG** with
right and bottom excluded. Pass either box directly to Pillow's `crop`.
The central 20 × 20 `sample` box stays away from the border. For edge controls,
group by `pair` and read from `side` 0 to 1 along `axis` x or y. The seam is
the right or bottom boundary of the first patch. Unused gray cells carry no IDs.

## Try the sensor layout

[The offline sensor experiment](SENSOR.md) maps this plan to the 6 × 6 tile structure of one public X100VI file. It verifies the decoded sensor values and sampling boxes with LibRaw. The PNGs remain digital illustrations.

## Before measuring an X100VI

[JackalCOB's fuji-look-charts](https://github.com/JackalCOB/fuji-look-charts)
describes separate geometry, edge and repeatability checks for an X-T4.
This independent layout borrows those experimental questions. It uses no
calibration constants from that body.

1. Establish an independently characterized input and an approved acquisition
   method. Record firmware, lens correction, output dimensions, crop, white
   balance, dynamic range and all look settings on the actual body.
2. Measure source-to-output registration, corner variation on neutral fields
   and edge spread along both axes. Choose sampling margins from those
   measurements. The preview coordinates and margins apply only to these PNGs.
3. Repeat identical conversions separately from repositioned colors. Check
   requested settings against returned metadata. Compare repeated renders
   before attributing differences to the fit. Keep controls and all repeats
   of one color out of the opposite split.
4. Freeze the transform and check it on independent photographs. Flat patches
   alone cannot establish grain, sharpening, texture or local contrast fidelity.
