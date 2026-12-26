import unittest

import numpy as np
from numpy.testing import assert_allclose
from skimage.color import lab2rgb

from fujibench.metrics import errors, patches


class SamplingTests(unittest.TestCase):
    def test_centered_grid_partial_borders_and_channel_order(self):
        a = np.zeros((11, 21, 3))
        b = np.zeros_like(a)
        a[1:9, 2:10] = [.1, .2, .3]
        a[1:9, 10:18] = [.4, .5, .6]
        b[1:9, 2:10] = [.6, .5, .4]
        b[1:9, 10:18] = [.3, .2, .1]
        x, y, coverage = patches(a, b)
        self.assertEqual(coverage, 1.0)
        # Large colour errors must never be a reason to drop a pair.
        assert_allclose(x, [[.1, .2, .3], [.4, .5, .6]])
        assert_allclose(y, [[.6, .5, .4], [.3, .2, .1]])

    def test_flatness_clipping_and_shared_mask(self):
        a = np.full((8, 8 * 8, 3), .5, dtype=np.float32)
        b = a.copy()
        # A range outlier, texture, a mild step and a single clipped channel
        # exercise independent controls. Neither side can admit the other.
        a[0, 0, 2] += 24 / 255
        b[::2, 8:16, 1] += 12 / 255
        a[:4, 16:24, 0] += 8 / 255
        b[:, 24:32, 1] = 1 / 255
        a[:, 32:40, 0] = 254 / 255
        b[:, 40:48, 2] = 1
        a[:, 48:56, 2] = 0
        a[::2, 56:, 1] += 4 / 255
        x, y, fraction = patches(a, b)
        self.assertEqual(fraction, 1 / 8)
        assert_allclose(x, [[.5, .5 + 2 / 255, .5]])
        assert_allclose(y, [[.5, .5, .5]])
        sy, sx, swapped = patches(b, a)
        self.assertEqual(fraction, swapped)
        assert_allclose(x, sx)
        assert_allclose(y, sy)

    def test_noncontiguous_image_spanning_multiple_strips(self):
        a = np.linspace(.1, .9, 35).repeat(8)
        image = np.broadcast_to(a[::-1, None, None], (len(a), 8, 3))
        x, y, fraction = patches(image, image)
        self.assertEqual(fraction, 1.0)
        assert_allclose(x[:, 0], a[::-8])
        assert_allclose(y, x)

    def test_no_evidence_is_empty(self):
        for shape in [(8, 8, 3), (0, 9, 3), (7, 99, 3), (10, 3, 3)]:
            x, y, fraction = patches(np.zeros(shape), np.zeros(shape))
            self.assertEqual(fraction, 0.0)
            self.assertEqual(x.shape, (0, 3))
            self.assertEqual(y.shape, (0, 3))
            self.assertEqual(errors(x, y).shape, (0,))

    def test_bad_values_and_silent_broadcasts_refused(self):
        for fn, shape in ((patches, (9, 9, 3)), (errors, (9, 3))):
            valid = np.ones(shape)
            for invalid in [valid[:1], valid[..., :2], valid.astype(np.uint8), valid.ravel()]:
                with self.assertRaises(ValueError):
                    fn(valid, invalid)
            for bad in [-.01, 1.01, np.inf, -np.inf, np.nan]:
                invalid = valid.copy()
                invalid.flat[-1] = bad
                with self.assertRaises(ValueError):
                    fn(invalid, valid)


class PerceptualTests(unittest.TestCase):
    def test_sharma_wu_dalal_in_gamut_examples(self):
        # Published CIELAB pairs 7, 11, 17, 25 and 33, including the hue seam.
        # https://www.hajim.rochester.edu/ece/sites/gsharma/ciede2000/
        a = lab2rgb(np.array([
            [50, 0, 0], [50, 2.49, -.001], [50, 2.5, 0],
            [60.2574, -34.0099, 36.2677], [6.7747, -.2908, -2.4247],
        ]))
        b = lab2rgb(np.array([
            [50, -1, 2], [50, -2.49, .0011], [73, 25, -18],
            [60.4626, -34.1751, 39.4387], [5.8714, -.0985, -2.2286],
        ]))
        expected = [2.3669, 7.2195, 27.1492, 1.2644, .6377]
        assert_allclose(errors(a, b), expected, rtol=0, atol=.00005)
        assert_allclose(errors(a, b), errors(b, a), rtol=0, atol=1e-10)
        assert_allclose(errors(a, a), np.zeros(5))
        assert_allclose(errors(a, b, mono=True), [0, 0, 23, .2052, .9033], atol=1e-9)

    def test_mono_uses_perceptual_lightness_including_extremes(self):
        a = np.zeros((2, 3))
        b = np.array([[1., 1., 1.], [.5, .5, .5]])
        assert_allclose(errors(a, b, mono=True), [100., 53.389], atol=.001)
        self.assertEqual(errors(a[:1], b[:1]).shape, (1,))
