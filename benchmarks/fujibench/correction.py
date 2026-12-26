"""Opt-in, frozen recipe corrections on top of a pinned camera-RGB simulation."""
from collections import defaultdict
from dataclasses import dataclass, replace
import re

from .model import Profile, fit
from .discover import grayscale
from .preview import Catalog, DECODER

FORMAT = "fujibench.correction.v1"


def freeze(pairs, catalog, slug, meta, inventory_id):
    """Fit only after evaluation, using exactly the same grouped sampling rule."""
    from .evaluate_looks import _identify, _points
    from .pipeline import _decoder, _training

    simulation = _identify(meta)["simulation"]
    groups = defaultdict(list)
    for pair in pairs:
        groups[pair.group].append(replace(pair, x=_points(pair, catalog, simulation)))
    if len(groups) < 3:
        raise ValueError("Need three or more usable capture groups")
    fitted = fit([_training(groups[g]) for g in sorted(groups)], mono=grayscale(meta))
    return dict(format=FORMAT, synthetic=False, decoder=_decoder(), camera_stage=DECODER,
                look=slug, **meta, simulation=simulation, catalog_sha256=catalog.digest,
                inventory_id=inventory_id, profile=fitted.to_dict())


@dataclass(frozen=True)
class Correction:
    table: Catalog
    simulation: str
    residual: Profile

    @property
    def mono(self):
        return self.residual.mono

    def predict(self, linear):
        """Accept a frame or an N×3 batch of camera samples. No sRGB input."""
        if linear.ndim == 2:
            return self.predict(linear[:, None, :])[:, 0]
        return self.residual.predict(self.table.render(linear, self.simulation))


def load(doc):
    from .evaluate_looks import _identify
    from .pipeline import _decoder

    catalog = Catalog.bundled()
    if (doc["format"] != FORMAT or doc["synthetic"] is not False
            or doc["decoder"] != _decoder() or doc["camera_stage"] != DECODER
            or doc["catalog_sha256"] != catalog.digest
            or not re.fullmatch(r"[0-9]+\.[0-9]+", doc["firmware"])
            or type(doc["mono"]) is not bool or not isinstance(doc["settings"], dict)
            or doc["simulation"] != _identify(doc)["simulation"]
            or doc["simulation"] not in catalog.looks
            or not re.fullmatch(r"[a-z0-9-]{1,100}", doc["look"])
            or not re.fullmatch(r"[0-9a-f]{64}", doc["inventory_id"])):
        raise ValueError("Camera correction requires matching settings, decoder and simulation tables")
    profile = Profile.from_dict(doc["profile"])
    if profile.method != "lut" or profile.mono is not grayscale(doc):
        raise ValueError("Inconsistent camera correction")
    model = Correction(catalog, doc["simulation"], profile)
    return (doc["model"], doc["firmware"]), doc["look"], model
