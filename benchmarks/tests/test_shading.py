"""Exercise the radial experiment with generated arrays only."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

from fujibench import pipeline, shading


class _Identity:
    digest = "test"

    def render(self, rgb, slug):
        return rgb


def _field(ev=.4):
    rgb = np.full((80, 120, 3), .31, dtype=np.float32)
    target = shading._gain(rgb, shading._radius2(rgb.shape), ev)
    return rgb, target


class ShadingTests(unittest.TestCase):
    def test_channel_ratios_center_scale_and_zoom(self):
        r = shading._radius2((31, 43))
        self.assertEqual(r[15, 21], 0)
        np.testing.assert_array_equal(r, r[::-1, ::-1])
        np.testing.assert_allclose(shading._radius2((31, 43), 2), r / 4)
        self.assertAlmostEqual(r[0, 0], .92 ** 2 * (15**2 + 21**2) / (15.5**2 + 21.5**2))
        values = np.array([[.2, .1, .8], [.2, .1, .8]], dtype=np.float32)
        out = shading._gain(values, np.array([0., 1.]), 1.)
        np.testing.assert_allclose(out, [[.2, .1, .8], [.4, .2, 1.]])
        with self.assertRaises(ValueError):
            shading._radius2((31, 43), 0)

    def test_fit_recovers_gain_without_observing_held_targets(self):
        rgb, target = _field()
        stats = shading._fit(rgb, target, _Identity())
        self.assertAlmostEqual(stats["gain_ev"], .4, places=3)
        self.assertEqual((stats["train_blocks"], stats["held_blocks"]), (75, 75))
        self.assertLess(stats["adjusted"], stats["base"])
        odd = np.indices((10, 15)).sum(axis=0) % 2 == 1
        target[odd.repeat(8, 0).repeat(8, 1)] = .25
        changed = shading._fit(rgb, target, _Identity())
        self.assertEqual(stats["gain_ev"], changed["gain_ev"])
        self.assertGreater(changed["adjusted"], changed["base"])

    def test_identity_and_missing_midtones(self):
        rgb, _ = _field()
        self.assertEqual(shading._fit(rgb, rgb, _Identity())["gain_ev"], 0)
        with self.assertRaisesRegex(ValueError, "midtones"):
            shading._fit(rgb, rgb * 0, _Identity())

    def test_transfer_scores_all_blocks_and_isolated_regions(self):
        x, y = _field()
        p = pipeline._pair("test", x, y, {"zoom": 1.}, True, x)
        stats = shading._photo(p, 1, _Identity(), "provia", False, .4)
        self.assertEqual(stats["blocks"], 150)
        self.assertGreater(stats["base_edge"], stats["base_center"])
        for key in ("adjusted", "adjusted_edge", "adjusted_center", "adjusted_p90"):
            self.assertEqual(stats[key], 0)
        # A larger burst wins the photo count, but still contributes just one group.
        loss = dict(stats, group=2, adjusted_edge=stats["base_edge"] + 1)
        summary = shading._summarize([stats, stats, stats, loss])
        self.assertEqual((summary["groups"], summary["edge_group_wins"]), (2, 1))
        self.assertEqual((summary["pairs"], summary["edge_wins"]), (4, 3))
        self.assertGreater(summary["group_median"]["adjusted_edge"], summary["adjusted_edge"])

    def test_check_donor_hash_and_disallow_reuse(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "input.json"
            path.write_text(json.dumps({"pairs": [{"capture": shading.DONOR_SHA256}]}))
            dest = Path(tmp) / "out"
            with patch.object(shading, "_camera") as camera:
                with self.assertRaisesRegex(ValueError, "7300"):
                    shading.run(path, path, dest)
                camera.assert_not_called()
            with patch.object(shading, "_control", return_value={"gain_ev": .4}), \
                    patch.object(shading.discover, "verify") as verify, \
                    patch.object(shading, "_inputs") as inputs:
                with self.assertRaisesRegex(ValueError, "out of the transfer"):
                    shading.run(path, path, dest)
                verify.assert_called_once()
                inputs.assert_not_called()
            self.assertFalse(dest.exists())

    def test_inventory_only_scored_never_fitted(self):
        x, y = _field()
        p = pipeline._pair("PRIVATE_GROUP", x, y, {"zoom": 1.}, True, x)
        info = dict(model="X100VI", firmware="1.31", mono=False,
                    settings=dict(FilmMode="Classic Chrome", WhiteBalanceFineTune="Red +20, Blue -40",
                                  ColorSpace="sRGB"))
        fixtures = ({"look": [p]}, {"look": info}, {})
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(shading, "_control", return_value={"gain_ev": .4}) as control, \
                patch.object(shading.Catalog, "bundled", return_value=_Identity()), \
                patch.object(shading.discover, "verify"), patch.object(shading, "_fit") as fit, \
                patch.object(shading, "_inputs", return_value=fixtures):
            path = Path(tmp) / "input.json"
            path.write_text(json.dumps({"pairs": [dict(capture="PRIVATE_HASH", target_sha256="PRIVATE",
                                                         raw="PRIVATE_PATH")]}))
            out = Path(tmp) / "out"
            summary = shading.run(path, path, out)
            control.assert_called_once()
            fit.assert_not_called()
            self.assertEqual(summary["looks"]["look"]["status"], "recipe-mismatch")
            self.assertEqual(summary["looks"]["look"]["adjusted_edge"], 0.)
            self.assertEqual([p.name for p in out.iterdir()], ["summary.json"])
            saved = (out / "summary.json").read_text()
            self.assertNotIn("PRIVATE", saved)
            self.assertEqual(json.loads(saved), summary)
            with self.assertRaises(FileExistsError):
                shading.run(path, path, out)
