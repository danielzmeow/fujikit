# Test whether a radial brightness correction transfers

Use this optional check when a simulation preview looks darker near the
edges than its camera JPEG. It fits a single brightness coefficient on one
public frame and tests it on your matched pairs. It leaves the normal
preview unchanged. The command writes no corrected photographs or profiles.

## Run locally

Install [FujiBench and ExifTool](README.md). Obtain the
[unaltered X100VI control](EVALUATE.md#check-one-public-file-without-fitting)
from raw.pixls.us and keep it outside your test inventory. Use an existing
`discover` inventory with full-size, camera-developed sRGB JPEGs. Choose
a new private output directory.

```sh
fujibench shading /path/to/7300.RAF ./inventory.json --out ./shading-check
```

The command verifies the public donor hash before decoding. It estimates
the gain **before reading the inventory**. It then verifies the inventory,
rejects the donor as a test capture and applies the same gain to every
usable pair. No network, camera or private calibration data is required for
the fit. Keep `summary.json` local. It contains an inventory digest and
per-photo scores with numbered groups. Source paths and pixels are omitted.

## Reproduce the fit

1. Align the public Provia frame and its embedded JPEG using the
   [benchmark registration](METHOD.md). Use centered, complete 8 × 8 blocks
   on the aligned comparison canvas. The donor has different firmware,
   sharpening and lens modulation settings from the measured Provia lattice.
2. Keep donor blocks with reference lightness strictly between 15 and 90 L*
   and all three mean linear camera channels below 0.85. Use even sums of
   zero-based row and column indices for fitting. Reserve odd sums for a
   spatial check. Neighboring blocks can share texture and lighting, so this
   check cannot establish accuracy on another photograph.
3. Measure distance from the aligned frame center in pixels. Divide by the
   half-diagonal, multiply by 0.92 for the benchmark's 4% trim on each side,
   then divide by the recorded digital zoom factor. Call the result `r`.
   This approximates a centered crop and assumes a centered optical axis.
4. Multiply each block's linear camera RGB by `2 ** (gain_ev * mean(r²))`,
   clip to [0, 1] and apply the fixed Provia lookup. Minimize the mean of
   `sqrt(ΔL*² + 1.5²)` on fitting blocks with a bounded scalar search
   from 0 to 1.5 stops including the endpoints. The coefficient gives
   the gain in stops at the nominal uncropped corner. Zero means no change.

The gain applies equally to all three linear channels. The fit uses
lightness only. There is no white-balance adjustment. Clipping and the
subsequent nonlinear film simulation can still change chroma.

## Read the transfer results

`control` reports `gain_ev`, fitting and held block counts, and median
absolute lightness errors before and after on held donor blocks only.
For transfer, the same fixed coefficient is applied **per pixel** before
the simulation. Both versions use the same geometry, reference and
complete blocks, including texture and clipping. The standard alignment
and minimum flat-area checks still govern photo eligibility.

| Fields in each look | Meaning |
| --- | --- |
| `base`, `adjusted` | All-block errors for the measured simulation alone and with radial gain |
| `*_center`, `*_edge` | Innermost and outermost fifths of blocks, ranked by mean squared radius |
| `*_p90` | 90th percentile across all blocks in a photo |
| `edge_wins`, `edge_group_wins` | Photos and capture groups where edge error decreased |
| `photos`, `by_group`, `group_median` | Individual scores, within-group medians and equal-weight median across groups |

Lower scores are better. Color uses CIEDE2000. Monochrome uses absolute
L* error and cannot assess tint. Each photo reports median block error
except for the 90th percentile. Top-level look scores are medians across
photos. Large bursts can dominate them. Compare against `group_median`,
check `excluded` and `skipped`, and read any [recipe differences](EVALUATE.md).
A single group can be scored because the inventory contributes no fitting
data. Such a result is descriptive only.

An edge improvement can coincide with worse center color. Compare all
regions and independent groups before drawing conclusions. This one-frame
experiment cannot separate lens falloff from scene content, lighting,
firmware, tone settings, lens corrections or residual geometry error.
Test additional apertures and independent scenes before adopting a gain.
