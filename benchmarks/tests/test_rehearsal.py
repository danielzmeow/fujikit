from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

from fujibench import charts, rehearsal
from fujibench.__main__ import main


class RehearsalTests(unittest.TestCase):
    def test_fit_uses_unique_training_samples_only(self):
        with tempfile.TemporaryDirectory() as temp, redirect_stdout(StringIO()) as out, \
                patch.object(rehearsal, "fit", wraps=rehearsal.fit) as fit:
            folder = Path(temp) / "charts"
            main(["charts", "--out", str(folder)])
            self.assertIn("Synthetic", out.getvalue())
            manifest = json.loads((folder / "manifest.json").read_text())
            stats = json.loads((folder / "summary.json").read_text())
            self.assertTrue(stats["synthetic"])
            self.assertLess(stats["fitted"], stats["uncorrected"])
            self.assertEqual(stats["holdout"], 512)
            self.assertEqual(stats["checked"], 2722)
            self.assertEqual(fit.call_count, 1)
            (x, y), = fit.call_args.args[0]
            np.testing.assert_array_equal(x, np.asarray(charts.samples(manifest, "train")) / 255)
            self.assertEqual(len(x), 729)
            np.testing.assert_array_equal(y, rehearsal._target(x))
            self.assertFalse(list(folder.glob("*.cube")))

    def test_donor_cli_prints_counts_only(self):
        counts = dict(files=2, uncompressed=1, lossless=1, lossy=0, other=0, unknown=0)
        with tempfile.TemporaryDirectory() as temp, redirect_stdout(StringIO()) as out, \
                patch("fujibench.donor.inspect_folder", return_value=counts):
            path = Path(temp) / "result.json"
            main(["donor", "--raw-dir", "PRIVATE", "--out", str(path)])
            self.assertNotIn("PRIVATE", out.getvalue())
            self.assertEqual(json.loads(path.read_text()), counts)
            self.assertEqual(path.stat().st_mode & 0o077, 0)
