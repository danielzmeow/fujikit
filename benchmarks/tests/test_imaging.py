"""Synthetic geometry, decode and colour-tag checks. No RAF or camera required."""

from io import BytesIO
from pathlib import Path
import unittest
from unittest.mock import patch

import cv2 as cv
import numpy as np
from numpy.testing import assert_allclose
from PIL import Image

from fujibench import imaging


def _image_file(fmt="JPEG", space=1, mode="RGB"):
    image = Image.new("RGB", (300, 200), "red")
    image.paste("blue", (150, 0, 300, 200))
    tags = Image.Exif()
    tags[274] = 6  # rotate clockwise
    if space is not None:
        tags[34665] = {40961: space}
    buf = BytesIO()
    image.convert(mode).save(buf, format=fmt, exif=tags)
    buf.seek(0)
    return buf


class InputTests(unittest.TestCase):
    def test_decode_uses_as_shot_white_balance_and_encodes_linear_srgb(self):
        pixels = np.broadcast_to(np.array([0, 16384, 65535], np.uint16), (80, 120, 3))
        with patch.object(imaging.rawpy, "imread") as read:
            convert = read.return_value.__enter__.return_value.postprocess
            convert.return_value = pixels
            result = imaging.decode(Path("synthetic.raf"))
        read.assert_called_once_with("synthetic.raf")
        flags = convert.call_args.kwargs
        self.assertTrue(flags["use_camera_wb"])
        self.assertFalse(flags["use_auto_wb"])
        self.assertTrue(flags["no_auto_bright"])
        self.assertEqual(flags["gamma"], (1, 1))
        self.assertEqual(flags["output_bps"], 16)
        self.assertEqual(flags["output_color"], imaging.rawpy.ColorSpace.sRGB)
        self.assertEqual(result.shape, (800, 1200, 3))
        assert_allclose(result[400, 600], [0, .5371, 1], atol=.0001)

    def test_reference_honours_orientation_and_srgb_tag(self):
        image = imaging.reference(_image_file())
        self.assertEqual(image.shape, (1200, 800, 3))
        self.assertEqual(image.dtype, np.float32)
        assert_allclose(image[100, 400], [1, 0, 0], atol=.01)
        assert_allclose(image[-100, 400], [0, 0, 1], atol=.01)

    def test_rejects_missing_or_wrong_colour_space_and_format(self):
        for fp in (_image_file(space=None), _image_file(space=65535),
                   _image_file(mode="L"), _image_file(fmt="PNG")):
            with self.assertRaises(ValueError):
                imaging.reference(fp)

    def test_digital_zoom_is_central_and_preserves_output_shape(self):
        source = np.zeros((80, 120, 3), dtype=np.float32)
        source[20:60, 30:60] = .25
        source[20:60, 60:90] = .75
        assert_allclose(imaging.frame(source, 1), source)
        zoomed = imaging.frame(source, 2)
        self.assertEqual(zoomed.shape, source.shape)
        assert_allclose(zoomed[:, :59], .25)
        assert_allclose(zoomed[:, 61:], .75)
        for zoom in (.99, 2.1, np.inf, np.nan):
            with self.assertRaises(ValueError):
                imaging.frame(source, zoom)

    def test_duplicate_key_captures_both_gradient_directions(self):
        ramp = np.linspace(0, 1, 9)[None, :, None]
        image = np.broadcast_to(ramp, (9, 9, 3))
        ones = (1 << 64) - 1
        self.assertEqual(imaging.duplicate_key(image), ones << 64)
        self.assertEqual(imaging.duplicate_key(image * .5), ones << 64)
        self.assertEqual(imaging.duplicate_key(image.transpose(1, 0, 2)), ones)


class AlignmentTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cells = np.random.default_rng(10).uniform(.15, .85, (160, 240, 3))
        cls.scene = cv.resize(cells.astype(np.float32), (1200, 800))

    def test_real_matcher_recovers_translation(self):
        shifted = np.roll(self.scene, (7, 11), axis=(0, 1))
        aligned, ref, stats = imaging.align(self.scene, shifted)
        self.assertEqual(aligned.shape, (520, 780, 3))
        self.assertEqual(aligned.shape, ref.shape)
        self.assertLess(np.abs(aligned - ref).mean(), .002)
        self.assertGreaterEqual(stats["matches"], 44)
        self.assertEqual(stats["validated"], (stats["matches"] + 3) // 4)
        self.assertLess(stats["median_px"], .5)
        self.assertGreater(stats["within_two_px"], .9)

    def test_rejects_blank_wrong_geometry_and_large_displacement(self):
        for target in (np.zeros_like(self.scene), self.scene.transpose(1, 0, 2),
                       self.scene[::2, ::2], np.roll(self.scene, (131, 150), axis=(0, 1))):
            with self.assertRaises(ValueError):
                imaging.align(self.scene, target)

    def test_perfect_fit_cannot_override_bad_holdout_or_padding(self):
        grid = np.mgrid[60:760:80, 80:1160:120].reshape(2, -1).T[:, ::-1].astype(float)
        for violation in ("holdout", "padding", "local"):
            pairs = np.stack([grid, grid], axis=1)
            if violation == "holdout":
                pairs[::4, 1, 0] += 5
            elif violation == "padding":
                pairs[:, 1, 1] += 40  # outside the 32-pixel top/bottom margin
            else:
                pairs /= 3
            with self.subTest(violation=violation), patch.object(imaging, "_matches", return_value=pairs):
                with self.assertRaises(ValueError):
                    imaging.align(self.scene, self.scene)

    def test_diagonal_and_thin_clusters_do_not_constrain_the_frame(self):
        x = np.linspace(-350, 350, 48)
        for wiggle, reason in ((0, "rank"), (12, "area")):
            # Both axes span more than half the image. The second example has
            # full rank but almost no support away from the diagonal.
            y = .85 * x + wiggle * np.sin(x / 41)
            points = np.column_stack((599.5 + x, 399.5 + y))
            pairs = np.stack((points, points), axis=1)
            with self.subTest(reason=reason), patch.object(imaging, "_matches", return_value=pairs):
                with self.assertRaisesRegex(ValueError, reason):
                    imaging.align(self.scene, self.scene)

    def test_count_inliers_again_after_the_last_trim(self):
        grid = np.mgrid[100:700:100, 100:1100:100].reshape(2, -1).T[:, ::-1].astype(float)
        pairs = np.stack((grid, grid), axis=1)
        # Of 45 training points, 24 have balanced +/-2.5 px residuals on a
        # ring. These cancel in the fit, survive the 3 px pass and leave 21
        # inliers at 2 px. All 15 held-out correspondences agree perfectly.
        i = np.arange(len(grid))
        ring = i[(i % 4 != 0) & (i >= 10) & (i < 50)][:24]
        angles = np.arange(24) * np.pi / 12
        points = [599.5, 399.5] + 200 * np.column_stack((np.cos(angles), np.sin(angles)))
        pairs[ring] = points[:, None, :]
        pairs[ring, 1, 0] += np.tile([2.5, -2.5], 12)
        with patch.object(imaging, "_matches", return_value=pairs):
            with self.assertRaisesRegex(ValueError, "inlying"):
                imaging.align(self.scene, self.scene)
