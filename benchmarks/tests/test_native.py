"""Camera-native input invariants, independent of any real photographs."""
from pathlib import Path
import unittest
from unittest.mock import patch

import numpy as np
import rawpy

from fujibench import imaging, native


class NativeTests(unittest.TestCase):
    def setUp(self):
        reader = patch("fujibench.native.rawpy.imread")
        self.addCleanup(reader.stop)
        self.raw = reader.start().return_value.__enter__.return_value
        self.raw.num_colors = 3
        self.raw.color_desc = b"RGBG"
        self.raw.camera_whitebalance = [512, 256, 384, 0]
        self.path = Path("synthetic.raf")

    def test_only_output_color_changes_from_baseline(self):
        # Both postprocess calls return the same linear samples so that any
        # later mismatch would indicate unintended changes in the comparison.
        rng = np.random.default_rng(17)
        self.raw.postprocess.return_value = rng.integers(
            0, 65536, size=(1320, 880, 3), dtype=np.uint16)
        baseline = imaging.decode(self.path)
        camera = native.decode_native(self.path)
        first, second = self.raw.postprocess.call_args_list
        self.assertEqual(first.kwargs["output_color"], rawpy.ColorSpace.sRGB)
        self.assertEqual(second.kwargs, {**first.kwargs, "output_color": rawpy.ColorSpace.raw})
        self.assertEqual(first.args, second.args)
        self.assertNotEqual(native.DECODER, imaging.DECODER)
        self.assertEqual(camera.shape, (1200, 800, 3))
        self.assertEqual(camera.dtype, np.float32)
        np.testing.assert_array_equal(camera, baseline)

    def test_linear_downsample_before_encoding_and_channel_order(self):
        pixels = np.zeros((1200, 2400, 3), dtype=np.uint16)
        pixels[:, ::2, 0] = 65535
        pixels[:, :, 1] = 100
        pixels[:, :, 2] = 65535
        self.raw.postprocess.return_value = pixels
        camera = native.decode_native(self.path)
        self.assertEqual(camera.shape, (600, 1200, 3))
        self.assertTrue(np.all((camera >= 0) & (camera <= 1)))
        np.testing.assert_allclose(camera[0, 0], [0.735357, 12.92 * 100 / 65535, 1], atol=1e-5)
        np.testing.assert_array_equal(camera[0, 0], camera[-1, -1])

    def test_missing_as_shot_wb_cannot_silently_use_auto_wb(self):
        for wb in (None, [1, 1], [0, 1, 1], [1, np.nan, 1], [1, 1, np.inf], [1e-6, 1, 1]):
            with self.subTest(wb=wb):
                self.raw.camera_whitebalance = wb
                with self.assertRaisesRegex(ValueError, "white balance"):
                    native.decode_native(self.path)
        self.raw.postprocess.assert_not_called()

    def test_rejects_non_rgb_sensor(self):
        for count, desc in ((4, b"RGBE"), (3, b"BGRG")):
            with self.subTest(count=count, desc=desc):
                self.raw.num_colors = count
                self.raw.color_desc = desc
                with self.assertRaisesRegex(ValueError, "RGB channels"):
                    native.decode_native(self.path)
        self.raw.postprocess.assert_not_called()

    def test_rejects_unexpected_samples(self):
        for shape, dtype in (((4, 8), np.uint16), ((4, 8, 4), np.uint16),
                             ((0, 8, 3), np.uint16), ((4, 8, 3), np.uint8)):
            with self.subTest(shape=shape, dtype=dtype):
                self.raw.postprocess.return_value = np.zeros(shape, dtype=dtype)
                with self.assertRaisesRegex(ValueError, "16-bit"):
                    native.decode_native(self.path)


if __name__ == "__main__":
    unittest.main()
