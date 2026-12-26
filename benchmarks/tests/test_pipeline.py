from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
from PIL import Image

from fujibench import pipeline as p
from fujibench.__main__ import main


def sample(group, level, n=64):
    x = np.full((n, 3), level)
    return p.Pair(group, x, x.copy(), .5, {})


class ValidationTests(unittest.TestCase):
    def test_only_time_groups_and_near_duplicates_merge_transitively(self):
        first = 0b111111
        second = first << 6 | first
        keys = [("a", 0), ("b", first), ("c", second), ("d", (1 << 128) - 1)]
        blank = [(None, None, 0)] * 5
        expected = dict(a="a", b="a", c="a", d="d")
        self.assertEqual(p._components(keys, blank), expected)
        self.assertEqual(p._components(keys[::-1], blank), expected)
        keys.append(("c", (1 << 128) - 2))
        self.assertEqual(set(p._components(keys, blank).values()), {"a"})

    def test_reframed_scene_grouped_across_time_windows(self):
        rng = np.random.default_rng(2)
        original = rng.random((420, 640, 3), dtype=np.float32)
        moved = np.roll(original, (42, 78), axis=(0, 1))
        other = rng.random(original.shape, dtype=np.float32)
        lm = [p.imaging.landmarks(frame) for frame in (original, moved, other)]
        keys = [(1, 0), (2, 2**48 - 1), (3, 2**95 - 1)]
        self.assertEqual(p._components(keys, lm), {1: 1, 2: 1, 3: 3})

    def test_equal_capture_weight_and_training_only_folds(self):
        pairs = [sample("a", .1, 500), sample("a", .2), sample("b", .3), sample("c", .4)]
        x, _ = p._training(pairs[:2])
        self.assertEqual(len(x), 128)
        self.assertAlmostEqual(x.mean(), .15)
        with patch.object(p, "fit", wraps=p.fit) as fit, \
                patch.object(p, "fit_curves", wraps=p.fit_curves) as curve:
            stats, _ = p._score(pairs, False, "color", dict(a=1, b=2, c=3), [])
        self.assertEqual(stats["groups"], 3)
        self.assertEqual(stats["pairs"], 4)
        self.assertEqual([f["pairs"] for f in stats["folds"]], [2, 1, 1])
        self.assertAlmostEqual(stats["group_median"]["lut"], 0, places=7)
        def seen(calls):
            return [sorted(set(np.concatenate([s[0] for s in c.args[0]])[:, 0])) for c in calls]
        expected = [[.3, .4], [.1, .2, .4], [.1, .2, .3]]
        self.assertEqual(seen(curve.call_args_list), expected)
        self.assertEqual(seen(fit.call_args_list),
                         [a for fold in expected for a in (fold, fold)] + [[.1, .2, .3, .4]])
        self.assertNotIn("all_blocks", stats)

    def test_stress_metric_includes_rails_and_border_centering(self):
        img = np.ones((8, 18, 3))
        img[:, 1:9] = 0
        np.testing.assert_array_equal(p._blocks(img), [[0]*3, [1]*3])
        with self.assertRaisesRegex(ValueError, "flat"):
            p._pair("g", img, img, {}, False)

    def test_minimum_group_floor_excludes_underdetermined_look(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "result"
            with self.assertRaisesRegex(ValueError, "three"):
                p._run({"x": [sample("a", .3)]*6}, {"x": {}}, {"x": {"geometry": 1}},
                       dest, False, synthetic=True)
            summary = json.loads((dest / "summary.json").read_text())
            self.assertFalse(summary["looks"])
            self.assertEqual(summary["skipped"]["x"]["groups"], 1)
            self.assertFalse(list(dest.glob("*.cube")))

    def test_bad_inventory_does_not_decode_or_write(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(p.imaging, "decode") as decode:
            inv = Path(tmp) / "private.json"
            out = Path(tmp) / "result"
            p.save(inv, {"pairs": [{"capture": "wrong"}]})
            with self.assertRaises(ValueError):
                p.evaluate(inv, out)
            decode.assert_not_called()
            self.assertFalse(out.exists())


class CommandTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def test_demo_private_outputs_and_refusal_to_overwrite(self):
        out = self.folder / "trial"
        with redirect_stdout(StringIO()) as capture:
            main(["demo", "--out", str(out), "--report"])
        self.assertIn("Synthetic", capture.getvalue())
        self.assertNotIn(str(self.folder), capture.getvalue())
        s = json.loads((out / "summary.json").read_text())
        self.assertTrue(s["synthetic"])
        self.assertEqual(len(s["looks"]), 2)
        self.assertEqual((out / "comparisons.html").read_text().count("data:image/jpeg;base64,"), 24)
        for look, result in s["looks"].items():
            self.assertEqual(result["groups"], 4)
            self.assertLess(result["lut"], result["affine"])
            self.assertAlmostEqual(result["all_blocks"], result["lut"], places=6)
            self.assertGreaterEqual(result["p90_blocks"], result["all_blocks"])
            self.assertIn("LUT_3D_SIZE 33", (out / f"{look}.cube").read_text())
            with self.assertRaisesRegex(ValueError, "camera profile"):
                p.preview(out / f"{look}.json", self.folder / "image.raf", out / "invalid.jpg")
        for path in [out, *out.iterdir()]:
            self.assertEqual(path.stat().st_mode & 0o077, 0)
        with redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            main(["demo", "--out", str(out)])

    def test_input_paths_omitted_from_filesystem_error(self):
        private = self.folder / "missing-secret.json"
        with redirect_stderr(StringIO()) as err, self.assertRaises(SystemExit):
            main(["evaluate", str(private), "--out", str(self.folder / "trial")])
        self.assertNotIn("secret", err.getvalue())
        self.assertNotIn(str(self.folder), err.getvalue())

    def test_preview_and_sheet_share_decode_and_reject_wrong_input(self):
        raf = self.folder / "private-filename.raf"
        profile = self.folder / "color.json"
        out = self.folder / "approx.jpg"
        sheet = self.folder / "sheet.html"
        x = np.random.default_rng(6).uniform(.1, .9, (64, 3))
        fitted = p.fit([(x, x)], mono=False)
        doc = dict(format="fujibench.preview.v1", synthetic=False, model="test",
                   firmware="1.0", look="test", mono=False, decoder=p._decoder(),
                   profile=fitted.to_dict())
        p.save(profile, doc)
        other = self.folder / "second.json"
        p.save(other, dict(doc, look="second"))
        with patch.object(p.discover, "camera_info", return_value=("test", "1.0", 1.0)) as camera, \
                patch.object(p.imaging, "decode", return_value=x.reshape(8, 8, 3)) as decode:
            p.preview(profile, raf, out)
            with Image.open(out) as image:
                self.assertEqual(image.size, (8, 8))
                self.assertFalse(image.getexif())
            p.sheet([profile, other], [raf], sheet)
            html = sheet.read_text()
            self.assertEqual(html.count("data:image/jpeg;base64,"), 3)
            self.assertNotIn("private-filename", html)
            self.assertEqual(decode.call_count, 2)
            camera.return_value = ("test", "1.1", 1.0)
            with self.assertRaisesRegex(ValueError, "firmware"):
                p.preview(profile, raf, out)
            camera.return_value = ("other", "1.0", 1.0)
            with self.assertRaisesRegex(ValueError, "Camera"):
                p.preview(profile, raf, out)
            self.assertEqual(decode.call_count, 2)
        mismatch = self.folder / "changed.json"
        p.save(mismatch, dict(doc, decoder={"stage": "other"}))
        with self.assertRaisesRegex(ValueError, "decoder"):
            p.preview(mismatch, raf, out)
