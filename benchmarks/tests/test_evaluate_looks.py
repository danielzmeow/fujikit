"""No camera files or network. Public donor is an explicit, separate check."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

from fujibench import evaluate_looks as bench, pipeline


def _meta(**tags):
    settings = dict(bench._NEUTRAL, ColorSpace="sRGB", FilmMode="Classic Chrome",
                    Saturation="0 (normal)")
    settings.update(tags)
    return dict(settings=settings, model="X100VI", firmware="1.31", mono=False)


class _Identity:
    digest = "synthetic"

    def render(self, image, slug):
        if slug not in ("classic-chrome", "provia", "acros-r"):
            raise AssertionError("Unexpected simulation")
        return image.copy()


def _pairs():
    rng = np.random.default_rng(94)
    result = []
    for g in ("first", "second", "third", "third"):
        x = rng.uniform(.18, .66, (8, 8, 3)).astype("float32").repeat(8, 0).repeat(8, 1)
        result.append(pipeline._pair(g, x, x * .75, {}, True, x * .75))
    return result


class LookBenchTests(unittest.TestCase):
    def test_exact_simulation_mapping_and_recorded_recipe_differences(self):
        catalog = bench.Catalog.bundled()
        self.assertEqual(set(catalog.looks), set(bench._COLOR.values()) | set(bench._MONO.values()))
        self.assertEqual(bench._identify(_meta())["status"], "recorded-settings-match")
        shifted = _meta(WhiteBalanceFineTune="Red +20, Blue -40", Saturation="+2 (high)")
        labels = bench._identify(shifted)
        self.assertEqual(labels["simulation"], "classic-chrome")
        self.assertEqual(labels["status"], "recipe-mismatch")
        self.assertEqual(labels["differences"], ["Saturation", "WhiteBalanceFineTune"])
        mono = _meta(Saturation="Acros Red Filter")
        mono["mono"] = True
        del mono["settings"]["FilmMode"]
        labels = bench._identify(mono)
        self.assertEqual(labels["simulation"], "acros-r")
        self.assertEqual(labels["status"], "incomplete-tags")
        self.assertEqual(labels["missing"], ["BWAdjustment", "BWMagentaGreen"])
        for invalid in (_meta(FilmMode="Classic Chrome variant"), _meta(ColorSpace="Adobe RGB"),
                        _meta(Saturation="Acros"), dict(_meta(), model="X100F")):
            with self.assertRaises(ValueError):
                bench._identify(invalid)

    def test_grouped_recipe_fit_does_not_observe_sibling_frames(self):
        pairs = _pairs()
        names = {"first": 1, "second": 2, "third": 3}
        with patch.object(bench, "fit", wraps=bench.fit) as fit:
            stats = bench._compare(pairs, _Identity(), "classic-chrome", False, names)
        self.assertEqual(fit.call_count, 6)
        self.assertEqual([r["pairs"] for r in stats["folds"]], [1, 1, 2])
        self.assertEqual(stats["measured"], 0.)
        self.assertEqual(stats["measured_all"], 0.)
        self.assertGreater(stats["base"], stats["adjusted"])
        for i, held in enumerate(sorted(names)):
            baseline, recipe = fit.call_args_list[i * 2:i * 2 + 2]
            self.assertEqual(len(baseline.args[0]), 2)
            self.assertEqual(len(recipe.args[0]), 2)
            for (_, y1), (x, y2) in zip(baseline.args[0], recipe.args[0]):
                np.testing.assert_array_equal(y1, y2)
                np.testing.assert_allclose(x, y2)
                for pair in pairs:
                    if pair.group == held:
                        self.assertFalse(np.isin(pair.y.ravel(), y1.ravel()).any())

    def test_reject_incomplete_or_unpaired_groups(self):
        pairs = _pairs()
        with self.assertRaisesRegex(ValueError, "three"):
            bench._compare(pairs[:2], _Identity(), "classic-chrome", False, {})
        pairs[0].alternate = None
        with self.assertRaisesRegex(ValueError, "Missing"):
            bench._compare(pairs, _Identity(), "classic-chrome", False, {})

    def test_requires_verified_inventory_and_keeps_paths_out_of_result(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "inventory.json"
            dest = Path(tmp) / "output"
            rows = [dict(raw="PRIVATE_PATH", capture="PRIVATE_ID", target_sha256="PRIVATE_JPEG")]
            path.write_text(json.dumps({"pairs": rows}))
            with patch.object(bench, "_inputs") as read:
                with self.assertRaises(ValueError):
                    bench.evaluate(path, dest)
                read.assert_not_called()
            self.assertFalse(dest.exists())
            info = {"example": _meta(), "other": _meta(FilmMode="Unknown")}
            data = ({"example": _pairs()}, info, {"example": {"Insufficient area": 1}})
            with patch.object(bench.discover, "verify") as verify, \
                    patch.object(bench, "_inputs", return_value=data), \
                    patch.object(bench.Catalog, "bundled", return_value=_Identity()):
                summary = bench.evaluate(path, dest)
            verify.assert_called_once_with(rows)
            self.assertEqual(summary["looks"]["example"]["excluded"], 1)
            self.assertIn("other", summary["skipped"])
            self.assertEqual([p.name for p in dest.iterdir()], ["summary.json"])
            self.assertNotIn("PRIVATE", (dest / "summary.json").read_text())
            self.assertEqual(json.loads((dest / "summary.json").read_text()), summary)

    def test_control_rejects_any_other_file_before_decoding(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(bench.rawpy, "imread") as decode:
            source, out = Path(tmp) / "7300.RAF", Path(tmp) / "out"
            source.write_bytes(b"not the public sample")
            with self.assertRaisesRegex(ValueError, "7300"):
                bench.control(source, out)
            self.assertFalse(out.exists())
            decode.assert_not_called()

    def test_control_does_no_fitting(self):
        image, ref, linear = _pairs()[0].images
        with tempfile.TemporaryDirectory() as tmp, patch.object(bench, "_embedded", return_value=ref), \
                patch.object(bench.imaging, "decode", return_value=image), \
                patch.object(bench, "_camera", return_value=linear), \
                patch.object(bench.imaging, "align_inputs", return_value=(image, ref, {}, linear)), \
                patch.object(bench.Catalog, "bundled", return_value=_Identity()), \
                patch.object(bench, "fit") as fit:
            stats = bench.control(Path("unused"), Path(tmp) / "control")
            fit.assert_not_called()
        self.assertEqual(stats["simulation"], "provia")
        self.assertEqual(stats["measured_all"], 0)
        self.assertGreater(stats["base_all"], 0)
