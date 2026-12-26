from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import cv2 as cv
import numpy as np

from fujibench import compare, imaging, pipeline
from fujibench.__main__ import main


def _samples():
    rng = np.random.default_rng(48)
    pairs = []
    for group in ("a", "b", "c", "c"):
        scene = rng.uniform(.2, .8, (10, 10, 3)).repeat(8, 0).repeat(8, 1)
        pairs.append(pipeline._pair(group, scene, scene, {}, True, scene.copy()))
    return pairs


class ComparisonTests(unittest.TestCase):
    def test_identical_decoders_have_equal_scores_and_no_spurious_wins(self):
        pairs = _samples()
        ids = dict(a=1, b=2, c=3)
        examples = []
        with patch.object(compare, "fit", wraps=compare.fit) as fit:
            stats = compare._paired(pairs, False, ids, examples)
        self.assertEqual(fit.call_count, 6)
        self.assertEqual(stats["camera_wins"] + stats["srgb_wins"], 0)
        self.assertEqual(len(examples), 4)
        self.assertEqual([f["pairs"] for f in stats["folds"]], [1, 1, 2])
        for row in stats["photos"]:
            for suffix in ("", "_all", "_p90"):
                self.assertAlmostEqual(row["srgb" + suffix], row["camera" + suffix])
        for fold, held in enumerate(("a", "b", "c")):
            calls = fit.call_args_list[2*fold:2*fold+2]
            first, second = [call.args[0] for call in calls]
            self.assertEqual(len(first), 2)
            for (x1, y1), (x2, y2) in zip(first, second):
                np.testing.assert_allclose(x1, x2)
                np.testing.assert_array_equal(y1, y2)
                for p in pairs:
                    if p.group == held:
                        self.assertFalse(np.any(np.isin(y1[:, 0], p.y[:, 0])))

    def test_alternate_cannot_select_smoother_or_easier_samples(self):
        source = np.full((64, 64, 3), .5)
        source[:8, :8] = 1.0
        other = np.zeros_like(source)
        other[8:16, 8:16] = 1.0
        pair = pipeline._pair("a", source, source, {}, True, other)
        self.assertEqual(len(pair.x), 63)
        self.assertEqual(pair.coverage, 63/64)
        self.assertEqual(pair.alternate.shape, pair.x.shape)
        self.assertEqual(pair.alternate.sum(), 3)

    def test_single_geometry_solution_and_consistent_legacy_alignment(self):
        cells = np.random.default_rng(81).uniform(.12, .87, (160, 240, 3))
        source = cv.resize(cells.astype(np.float32), (1200, 800))
        reference = np.roll(source, (5, 7), axis=(0, 1))
        old = imaging.align(source, reference)
        with patch.object(imaging, "_matches", wraps=imaging._matches) as matches:
            a, b, qc, other = imaging.align_inputs(source, reference, 1-source)
            matches.assert_called_once()
        np.testing.assert_array_equal(old[0], a)
        np.testing.assert_array_equal(old[1], b)
        self.assertEqual(old[2], qc)
        np.testing.assert_allclose(a + other, 1.0, atol=1e-6)
        with self.assertRaisesRegex(ValueError, "geometry mismatch"):
            imaging.align_inputs(source, reference, source[1:])

    def test_same_sampling_and_scores_as_default_evaluate(self):
        pairs = _samples()
        ids = dict(a=1, b=2, c=3)
        for mono in (True, False):
            trial = compare._paired(pairs, mono, ids)
            original = [pipeline._pair(p.group, *p.images[:2], {}, True) for p in pairs]
            old, _ = pipeline._score(original, mono, "example", ids, [])
            for a, b in zip(old["photos"], trial["photos"], strict=True):
                self.assertEqual(a["group"], b["group"])
                self.assertEqual(a["patches"], b["patches"])
                self.assertEqual(a["lut"], b["srgb"])
                self.assertEqual(a["all_blocks"], b["srgb_all"])

    def test_comparison_cli_no_release_profiles_or_paths(self):
        pairs = _samples()
        original = dict(mono=False, model="synthetic", firmware="test", settings={})
        with tempfile.TemporaryDirectory() as tmp, patch.object(compare.discover, "verify") as verify, \
                patch.object(compare, "_inputs", return_value=({"example": pairs},
                             {"example": original}, {})):
            dest = Path(tmp) / "comparison"
            manifest = Path(tmp) / "inventory.json"
            manifest.write_text(json.dumps({"pairs": [{"raw": "PRIVATE_NAME"}]}))
            with redirect_stdout(StringIO()) as capture:
                main(["compare", str(manifest), "--out", str(dest), "--report"])
            verify.assert_called_once()
            self.assertNotIn("PRIVATE_NAME", capture.getvalue())
            self.assertEqual({x.name for x in dest.iterdir()}, {"summary.json", "comparisons.html"})
            for file in dest.iterdir():
                self.assertNotIn("PRIVATE_NAME", file.read_text())
                self.assertEqual(file.stat().st_mode & 0o077, 0)
            self.assertEqual((dest / "comparisons.html").read_text().count("data:image/jpeg;"), 12)
            self.assertEqual(json.loads((dest / "summary.json").read_text())["looks"]["example"]["groups"], 3)

    def test_refuse_incomplete_alternate_sample_or_too_few_groups(self):
        pairs = _samples()
        with self.assertRaisesRegex(ValueError, "three"):
            compare._paired(pairs[:2], True, {})
        pairs[0].alternate = pairs[0].x[:10]
        with self.assertRaisesRegex(ValueError, "alternate"):
            compare._paired(pairs, True, {})
