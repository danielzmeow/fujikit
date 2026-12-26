"""Small invented sensor planes exercise the verifier without a RAF fixture."""
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np
import rawpy

from fujibench import roundtrip


class RoundTripTests(unittest.TestCase):
    def setUp(self):
        # Two adjacent, non-tile-aligned patches span a strip boundary. The
        # second has equal DN in all three channels, but must still cover RGB.
        rows = ["GGRGGB", "GGBGGR", "BRGRBG", "GGBGGR", "GGRGGB", "RBGBRG"]
        tile = np.array([["RGB".index(c) for c in line] for line in rows], np.uint8)
        colors = np.tile(tile, (17, 3))
        self.expected = np.full(colors.shape, 1023, np.uint16)
        self.expected[1:100, 1:10] = np.choose(colors[1:100, 1:10], [1401, 6123, 15000])
        self.expected[1:100, 10:18] = 5021
        self.patches = [
            dict(patch=[1, 1, 10, 100], sample=[2, 3, 8, 9], codes=[1401, 6123, 15000]),
            dict(patch=[10, 1, 18, 100], sample=[12, 93, 18, 99], codes=[5021] * 3),
        ]
        self.raw = SimpleNamespace(
            raw_type=rawpy.RawType.Flat, num_colors=3, color_desc=b"RGBG", white_level=16383,
            raw_pattern=tile, raw_colors=colors, raw_image=self.expected.copy(),
        )
        self.reader = self.enterContext(patch.object(rawpy, "imread"))
        self.reader.return_value.__enter__.return_value = self.raw

    def verify(self):
        with patch.object(roundtrip, "_SHAPE", (102, 18)):
            return roundtrip.verify(Path("synthetic.RAF"), self.expected, self.patches)

    def test_counts_every_pixel_and_unique_sample_sites(self):
        result = self.verify()
        self.assertEqual(result, dict(pixels=1836, patches=2, sample_pixels=72,
                                      sample_rgb_counts=[16, 40, 16]))
        self.reader.return_value.__exit__.assert_called_once()

    def test_wrong_real_sensor_dimensions_rejected_before_opening(self):
        with self.assertRaises(ValueError):
            roundtrip.verify(Path("synthetic.RAF"), self.expected, self.patches)
        self.reader.assert_not_called()

    def test_sensor_border_is_included_in_exact_comparison(self):
        self.raw.raw_image[-1, -1] += 1
        with self.assertRaisesRegex(ValueError, "mosaic"):
            self.verify()

    def test_writer_and_expected_can_agree_on_a_wrong_patch_edge(self):
        self.raw.raw_image[99, 9] = self.expected[99, 9] = 1300
        with self.assertRaisesRegex(ValueError, "patch"):
            self.verify()

    def test_shifted_cfa_and_isolated_phase_error_are_rejected(self):
        self.raw.raw_colors[-1, -1] = 2
        with self.assertRaisesRegex(ValueError, "CFA"):
            self.verify()
        self.raw.raw_colors = np.tile(self.raw.raw_pattern, (17, 3))
        self.raw.raw_pattern = np.roll(self.raw.raw_pattern, 1, axis=1)
        with self.assertRaisesRegex(ValueError, "CFA"):
            self.verify()

    def test_malformed_sensor_output(self):
        for key, value in (("num_colors", 4), ("raw_image", self.expected.astype(np.int16)),
                           ("raw_image", self.expected[:-1]), ("raw_colors", self.raw.raw_colors[:, 1:])):
            with self.subTest(key=key), patch.object(self.raw, key, value):
                with self.assertRaises(ValueError):
                    self.verify()

    def test_bad_declared_coordinates_codes_and_sample_support(self):
        for key, value in (("patch", [-1, 0, 8, 10]), ("patch", [1, 1, 11, 100]),
                           ("sample", [1, 1, 2, 2]), ("sample", [0, 1, 10, 8]),
                           ("sample", [1, 1, 1, 8]), ("sample", [1, 1, 8., 8]),
                           ("codes", [False, 2, 3]), ("codes", [0, 0, 16384]),
                           ("codes", [15000, 6123, 1401])):
            with self.subTest(key=key, value=value), patch.dict(self.patches[0], {key: value}):
                with self.assertRaises(ValueError):
                    self.verify()
        self.patches.clear()
        with self.assertRaises(ValueError):
            self.verify()

    def test_decode_error_does_not_leak_path(self):
        for error in (OSError("private path"), rawpy.LibRawDataError("private path")):
            self.reader.side_effect = error
            with self.assertRaises(ValueError) as caught:
                self.verify()
            self.assertNotIn("private", str(caught.exception))
            self.assertTrue(caught.exception.__suppress_context__)
