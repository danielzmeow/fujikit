"""Independent synthetic RGB inputs. No external files or camera required."""
import json
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import rawpy

from fujibench.readback import measure


class ReadbackTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "test.raf.fixture"
        self.path.touch()
        self.patch = dict(id="gray", role="train", codes=[1023] * 3, sample=[0, 6, 6, 12])
        mocked = patch("fujibench.readback.rawpy.imread")
        self.open = mocked.start()
        self.addCleanup(mocked.stop)
        self.raw = self.open.return_value.__enter__.return_value
        self.raw.sizes = SimpleNamespace(raw_width=7872, raw_height=5196, left_margin=0,
                                         top_margin=6, width=7752, height=5178)
        self.image = np.zeros((2589, 3876, 3), dtype=np.uint16)
        self.raw.postprocess.return_value = self.image

    def test_visible_crop_half_size_and_channel_gains(self):
        # Equal DNs above black imply different RGB levels after camera WB.
        codes = [1023 + 302 * 8] * 3
        expected = np.array([682 * 8, 302 * 8, 448 * 8]) / 15360
        self.image[0:3, 0:3] = np.rint(expected * 65535).astype(np.uint16)
        self.image[0, 0] = 65535  # One hot pixel must not bias a median.
        self.image[-3:, -3:] = 65535
        reports, rgb = measure(self.path, [
            dict(self.patch, codes=codes),
            dict(self.patch, id="far", role="edge", codes=[16383] * 3,
                 sample=[7746, 5178, 7752, 5184]),
            dict(self.patch, id="black", sample=[6, 6, 12, 12]),
        ])
        self.assertIs(rgb, self.image)
        self.assertEqual(reports["count"], 3)
        a, b, c = reports["patches"]
        np.testing.assert_allclose(a["expected"], expected)
        np.testing.assert_allclose(a["measured"], expected, atol=0.5 / 65535)
        self.assertEqual((b["id"], b["role"], b["measured"]), ("far", "edge", [1.] * 3))
        self.assertEqual(c["measured"], [0.] * 3)
        self.assertLessEqual(reports["max_abs_error"], 0.5 / 65535)
        json.dumps(reports, allow_nan=False)
        self.raw.postprocess.assert_called_once_with(
            use_camera_wb=True, no_auto_bright=True, gamma=(1, 1), output_bps=16, user_flip=0,
            half_size=True, output_color=rawpy.ColorSpace.raw, adjust_maximum_thr=0)
        self.open.return_value.__exit__.assert_called_once()

    def test_reports_mismatch_without_rescaling_or_threshold(self):
        self.image[:3, :3] = [0, 21845, 65535]
        report, _ = measure(self.path, [self.patch])
        self.assertAlmostEqual(report["median_abs_error"], 1 / 3)
        self.assertEqual(report["max_abs_error"], 1)
        self.assertEqual(report["patches"][0]["max_abs_error"], 1)

    def test_detect_channel_swap_even_when_median_is_zero(self):
        # Three probes have one vote each, independent of sample area.
        self.image[0:3, 0:3] = [0, 0, 65535]
        self.image[0:3, 3:6] = [0, 65535, 0]
        self.image[0:6, 6:12] = [0, 0, 65535]
        report, _ = measure(self.path, [
            dict(self.patch, id="r", codes=[16383, 1023, 1023]),
            dict(self.patch, id="g", codes=[1023, 16383, 1023], sample=[6, 6, 12, 12]),
            dict(self.patch, id="b", codes=[1023, 1023, 16383], sample=[12, 6, 24, 18]),
        ])
        self.assertEqual(report["median_abs_error"], 0)
        self.assertEqual(report["max_abs_error"], 1)
        self.assertEqual([p["max_abs_error"] for p in report["patches"]], [1, 0, 0])

    def test_invalid_patches_fail_before_open(self):
        for changes in (dict(sample=[0, 0, 6, 6]), dict(sample=[0, 6, 6, 6]),
                        dict(sample=[0, 6, 6, 13]), dict(sample=[0, 6, 7758, 12]),
                        dict(sample=[0., 6, 6, 12]), dict(codes=[-1, 0, 0]),
                        dict(codes=[16384, 0, 0]), dict(codes=[0, True, 1]), dict(id="")):
            with self.assertRaises(ValueError):
                measure(self.path, [dict(self.patch, **changes)])
        for patches in ([], [self.patch] * 2):
            with self.assertRaises(ValueError):
                measure(self.path, patches)
        self.open.assert_not_called()

    def test_reject_wrong_geometry_or_output(self):
        self.raw.sizes.top_margin = 0
        with self.assertRaises(ValueError):
            measure(self.path, [self.patch])
        self.raw.postprocess.assert_not_called()
        self.raw.sizes.top_margin = 6
        for bad in (self.image[:-1], self.image.view(np.int16)):
            self.raw.postprocess.return_value = bad
            with self.assertRaises(ValueError):
                measure(self.path, [self.patch])

    def test_reject_non_fixture(self):
        other = self.path.with_name("test.raf")
        other.touch()
        with self.assertRaises(ValueError):
            measure(other, [self.patch])
        self.open.assert_not_called()
