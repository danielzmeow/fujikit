# FujiBench

**See how close an offline preview gets to your camera.** Pair an X100VI RAF with a JPEG you already developed on the camera. Compare four ways of rendering color on held-out groups. Use the resulting profile to preview a look across more RAFs without a cable.

This experimental Python tool lives outside the Swift package. It makes no network requests and never talks to a camera. For full-resolution development with the camera’s own processor, use [FujiKit batch RAW](../docs/BATCH-RAW.md).

## Try it without photographs

From a FujiKit checkout, use Python 3.12 and a fresh local working directory. The demo generates its own swatches with known mathematical transforms.

```sh
cd benchmarks
work="$(mktemp -d)"
python3.12 -m venv "$work/venv"
. "$work/venv/bin/activate"
python -m pip install -c requirements.txt .
fujibench demo --out "$work/demo" --report
```

Open `$work/demo/comparisons.html` in a browser. Each row shows the input, a prediction from a model that never saw that group, and the synthetic reference. The demo checks installation and numerical behavior. Its results say nothing about a camera.

## Calibrate a look from your own files

Install ExifTool for real photos (`brew install exiftool` on macOS). Keep the same environment active. Use a private folder outside version control and cloud sync. Substitute your input directories below. Repeat `--jpeg-dir` for additional folders. Each command needs a **new** output path.

```sh
fujibench discover --raw-dir /path/to/rafs --jpeg-dir /path/to/renders --out "$work/pairs.json"
fujibench evaluate "$work/pairs.json" --out "$work/study" --report
```

* Supply original X100VI RAFs and full-size 7728 × 5152 sRGB camera JPEGs tagged `Re-developed from RAW`. A thumbnail, the JPEG taken alongside a RAF or an editor export won't work. Keep the original metadata.
* Use one firmware version. Different recorded settings separate looks even when the film simulation name is the same. Missing or ambiguous matches may reduce the usable set. The inventory records counts and absolute paths. Review it locally before evaluation.
* Start with several distinct scenes per recipe. At least three usable capture groups must survive pairing, alignment, merging and patch selection. Include multiple sessions, subjects and lighting conditions. A single burst can count as just one group.
* The inventory is rechecked against the files. Repeat discovery to check for missing inputs. Metadata matching cannot authenticate a JPEG against forgery or reconstruct controls absent from its tags.
* Budget for small studies. Visual grouping compares pairs of captures and scales quadratically. `--report` retains aligned images and predictions in memory, roughly 15 MB per eligible pair plus decoding and model overhead. Omit it for scores and profiles alone.

### Read the results

| File | How to use it |
| --- | --- |
| `summary.json` | Inspect exclusions, per-photo scores, group medians, settings, coverage, decoder and versions. A skipped look gets no profile. |
| `comparisons.html` | With `--report`, compare every eligible prediction to its reference. Also check all aligned blocks including edges and clipping. Contains photos. |
| `<look>.json` | Use the fitted preview profile with a compatible RAF. This final fit uses all eligible groups after scoring. |
| `<look>.cube` | A 33³ lookup table for the same encoded sRGB input stage. Use trilinear interpolation. A different RAW converter, an already rendered JPEG or a log input can change the result substantially. |

Lower is closer. Compare the LUT against the affine transform **and** the affine transform with tone curves. Check how often it wins, inspect the worst photos and compare the photo median with `group_median` when some groups contain many more exposures. Color uses CIEDE2000. Monochrome scores only lightness. These numbers measure different things.

Read [how we split, align and score](METHOD.md) before comparing results. A low score on flat regions leaves grain, detail, white balance changes, local contrast, clipped colors and other lighting conditions open. Use new shoots for an independent test.

### Preview another shoot

Use actual profile names from your study. Replace the example RAF paths. The sheet decodes each frame once and places the selected looks side by side.

```sh
fujibench preview "$work/study/classic-chrome.json" /path/to/frame.RAF --out "$work/estimate.jpg"
fujibench sheet --profile "$work/study/classic-chrome.json" \
  --profile "$work/study/acros-red-filter.json" /path/to/new/*.RAF --out "$work/looks.html"
```

Previews use recorded white balance and a centered digital zoom crop when present. JPEGs have a 1200 px long edge. The standalone preview has no camera reference for alignment or lens correction. Profiles are specific to the input stage, body model, firmware and observed recipe. The preview command rejects demo profiles and mismatched model, firmware or decoder versions.

### Check the saved profile on new camera renders

Keep the original inventory and profile. Choose new frames, ideally from a different shoot. Develop them on the same model and firmware with the same recipe. Put only the resulting new references in the second JPEG directory.

```sh
fujibench discover --raw-dir /path/to/new --jpeg-dir /path/to/new-renders --out "$work/new.json"
fujibench check "$work/new.json" --training "$work/pairs.json" \
  --profile "$work/study/classic-chrome.json" --out "$work/check" --report
```

Supply a matching `--profile` for each look. The check runs the saved LUT without fitting it again. It requires the original inventory digest and rejects repeat RAF or reference hashes, a different decoder, or changed recorded settings. It cannot catch every re-encoded duplicate, a repeated scene or an edited profile. Inspect the actual subjects and save the profile before collecting the new references. You can check a single pair, but that only measures that pair.

All outputs are local. Both HTML files embed images. The inventory contains paths and file hashes. Treat the profiles and reports as private too. Keep original photos, metadata dumps, profiles and generated outputs out of issues and pull requests.

## Build on this

```python
from fujibench.metrics import errors, patches
from fujibench.model import fit

# Each training tuple contains (N, 3) encoded sRGB patch means for one group.
def measure(training_groups, aligned_input, aligned_reference):
    profile = fit(training_groups, mono=False)
    x, y, coverage = patches(aligned_input, aligned_reference)
    if len(x) < 32 or coverage < 0.01:
        raise ValueError("Too little flat area")
    return errors(profile.predict(x), y), coverage
```

Run `python -m unittest discover -s tests` in this directory. Tests and CI use synthetic fixtures only. To support another body, start with metadata, crop and pairing tests. Keep the input transform versioned. Compare a new method on the same held-out groups and masks.

The approach draws on [JackalCOB’s fuji-look-charts](https://github.com/JackalCOB/fuji-look-charts). Their X-T4 chart study uses a physical camera to sample color systematically. This experiment learns from existing paired photographs. It ships no vendor rendering engine, camera data or pretrained film simulations.
