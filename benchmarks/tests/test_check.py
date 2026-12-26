import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

from fujibench import check, pipeline as p


class FrozenTests(unittest.TestCase):
    def setUp(self):
        self.training = [dict(capture="one", target_sha256="old")]
        self.meta = dict(mono=False, model="test", firmware="1.0", settings={"color": 2})
        self.row = dict(self.meta, capture="two", target_sha256="new", look="look")
        pixels = np.random.default_rng(12).uniform(.2, .8, (90, 3))
        profile = p.fit([(pixels, pixels)], mono=False)
        self.profile = dict(self.meta, format="fujibench.preview.v1", look="look-id",
                            synthetic=False, inventory_id=p._inventory_id(self.training),
                            decoder=p._decoder(), profile=profile.to_dict())

    def test_different_paths_and_row_order_preserve_fingerprint(self):
        a = self.training + [self.row]
        b = [dict(row, raw="/moved/elsewhere") for row in reversed(a)]
        self.assertEqual(p._inventory_id(a), p._inventory_id(b))

    def test_reusing_a_training_input_or_target_is_rejected_even_for_another_look(self):
        for field in ("capture", "target_sha256"):
            new = dict(self.row, **{field: self.training[0][field]})
            with self.assertRaisesRegex(ValueError, "repeats"):
                check._select(self.training, [new], [self.profile])

    def test_rejects_wrong_recipe_firmware_and_training_set(self):
        for field in ("mono", "firmware", "model", "settings"):
            with self.assertRaisesRegex(ValueError, "matching profiles"):
                check._select(self.training, [dict(self.row, **{field: None})], [self.profile])
        with self.assertRaisesRegex(ValueError, "training inventory"):
            check._select([], [self.row], [self.profile])
        with self.assertRaisesRegex(ValueError, "distinct"):
            check._select(self.training, [self.row], [self.profile, self.profile])

    def test_scores_without_refitting_or_writing_profiles(self):
        a = np.full((64, 64, 3), .4)
        pair = p._pair("group", a, a, {}, True)
        with tempfile.TemporaryDirectory() as tmp, patch.object(p, "fit", side_effect=AssertionError), \
                patch.object(check.discover, "verify") as verify, \
                patch.object(check, "_inputs", return_value=({"look-id": [pair]},
                             {"look-id": self.meta}, {})) as inputs:
            folder = Path(tmp)
            training, new, model, dest = [folder / label for label in ("train", "new", "model", "out")]
            p.save(training, {"pairs": self.training})
            p.save(new, {"pairs": [self.row]})
            p.save(model, self.profile)
            result = check.check_profiles(training, new, [model], dest, True)
            self.assertAlmostEqual(result["looks"]["look-id"]["lut"], 0)
            verify.assert_called_once_with([self.row])
            self.assertEqual(inputs.call_args.args[0][0]["look"], "look-id")
            self.assertEqual({f.name for f in dest.iterdir()}, {"summary.json", "comparisons.html"})
            self.assertEqual(json.loads((dest / "summary.json").read_text()), result)
