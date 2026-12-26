import copy
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

from fujibench import correction, evaluate_looks as bench, pipeline


def fixture(simulation="classic-chrome", tint=0):
    mono = simulation != "classic-chrome"
    settings = dict(ColorSpace="sRGB")
    if mono:
        settings.update(Saturation="B&W Sepia" if simulation == "sepia" else "Acros Red Filter",
                        BWAdjustment=tint, BWMagentaGreen=0)
    else:
        settings.update(FilmMode="Classic Chrome", Saturation="0 (normal)")
    meta = dict(settings=settings, model="X100VI", firmware="1.31", mono=mono)
    cat = bench.Catalog.bundled()
    rng = np.random.default_rng(71)
    pairs = []
    for group in range(3):
        rgb = rng.uniform(.08, .35, (9, 10, 3)).astype("float32").repeat(8, 0).repeat(8, 1)
        ref = cat.render(rgb, simulation)
        if tint:
            ref[..., 0] += .035
        pairs.append(pipeline._pair(str(group), rgb, ref, {}, True, rgb))
    return cat, pairs, meta


class FrozenCorrections(unittest.TestCase):
    def test_freeze_round_trip_and_wrong_input(self):
        cat, pairs, meta = fixture()
        doc = correction.freeze(pairs, cat, "look", meta, "a"*64)
        camera, slug, frozen = pipeline._read_profile(doc)
        self.assertEqual((camera, slug), (("X100VI", "1.31"), "look"))
        rgb = pairs[0].images[2]
        y = frozen.predict(rgb)
        np.testing.assert_allclose(y, cat.render(rgb, "classic-chrome"), atol=1e-5)
        np.testing.assert_array_equal(frozen.predict(rgb.reshape(-1, 3)), y.reshape(-1, 3))
        for key, value in dict(camera_stage="other", catalog_sha256="f"*64, synthetic=True,
                               simulation="provia", decoder={}, inventory_id=None, firmware="1.3a",
                               mono=1, look="../private", settings={}).items():
            with self.assertRaises((ValueError, TypeError)):
                pipeline._read_profile(doc | {key: value})
        damaged = copy.deepcopy(doc)
        damaged["profile"]["values"][0][0][0][0] = -1
        with self.assertRaises(ValueError):
            pipeline._read_profile(damaged)
        with self.assertRaisesRegex(ValueError, "three"):
            correction.freeze(pairs[:2], cat, "look", meta, "a"*64)

    def test_monochrome_film_can_have_a_colored_output(self):
        for simulation, tint, gray in (("acros-r", 0, True), ("sepia", 0, False), ("acros-r", -1, False)):
            cat, pairs, meta = fixture(simulation, tint)
            doc = correction.freeze(pairs, cat, "example", meta, "a"*64)
            self.assertIs(doc["profile"]["mono"], gray)
            frozen = correction.load(doc)[2]
            y = frozen.predict(np.full((1, 3), .18, np.float32))
            self.assertEqual(float(np.ptp(y)) > .01, not gray)

    def test_report_does_not_use_final_profile_for_scoring(self):
        cat, pairs, meta = fixture()
        rows = [dict(raw="PRIVATE_PATH", capture="PRIVATE_ID", target_sha256="PRIVATE_TARGET")]
        with tempfile.TemporaryDirectory() as tmp, patch.object(bench.discover, "verify"), \
                patch.object(bench, "_inputs", return_value=({"look": pairs}, {"look": meta}, {})):
            path = Path(tmp)/"inventory.json"
            pipeline.save(path, {"pairs": rows})
            a = bench.evaluate(path, Path(tmp)/"a")
            dest = Path(tmp)/"b"
            b = bench.evaluate(path, dest, fit_profiles=True, report=True)
            profile = b["looks"]["look"].pop("correction")
            self.assertEqual(a, b)
            self.assertIsInstance(pipeline._load(dest/profile)[2], correction.Correction)
            html = (dest/"comparisons.html").read_text()
            self.assertNotIn("PRIVATE_PATH", html)
            self.assertEqual(html.count("data:image/jpeg;base64,"), 12)
            self.assertFalse((dest/profile).stat().st_mode & 0o077)
