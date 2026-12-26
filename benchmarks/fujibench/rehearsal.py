"""Exercise the sampling plan with a fixed numerical target, without camera evidence."""
import json
from pathlib import Path

import numpy as np

from . import charts
from .metrics import errors
from .model import fit
from .pipeline import save


def _target(rgb):
    # A smooth tone change plus channel mixing. Chosen independently of any camera.
    mixing = np.array([[.82, .12, .06], [.05, .90, .05], [.12, .04, .84]])
    v = rgb @ mixing.T
    return .04 + .92 * v**2 * (3 - 2*v)


def rehearse(dest: Path):
    summary = charts.plan(dest)
    manifest = json.loads((dest / "manifest.json").read_text(encoding="utf-8"))
    train, holdout = [np.asarray(charts.samples(manifest, split), dtype=np.float64) / 255
                      for split in ("train", "holdout")]
    if set(map(tuple, train)) & set(map(tuple, holdout)):
        raise ValueError("Holdout leaked into chart training")
    # Fit once on unique training values. Repeats, controls and holdout never enter fit.
    profile = fit([(train, _target(train))], mono=False)
    reference = _target(holdout)
    delta = errors(profile.predict(holdout), reference)
    summary.update(format="fujibench.rehearsal.v1", target="synthetic-channel-mix-smoothstep-v1",
                   metric="CIEDE2000", uncorrected=float(np.median(errors(holdout, reference))),
                   fitted=float(np.median(delta)), p95=float(np.percentile(delta, 95)))
    save(dest / "summary.json", summary)
    return summary
