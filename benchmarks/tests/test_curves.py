"""Synthetic comparisons for the independent tone curve baseline."""
import unittest

import numpy as np

from fujibench.curves import fit_curves


class CurveTests(unittest.TestCase):
    def setUp(self):
        self.rng = np.random.default_rng(671)
        self.rgb = self.rng.random((2000, 3))

    def test_recovers_distinct_brightness_curves_on_new_colors(self):
        def render(x):
            return 0.04 + 0.90 * x ** np.array([1.8, 1.5, 0.70])

        profile = fit_curves([(self.rgb, render(self.rgb))], mono=False)
        other = self.rng.random((1000, 3))
        before = abs(profile.affine.predict(other) - render(other)).mean()
        after = abs(profile.predict(other) - render(other)).mean()
        self.assertLess(after, 0.55 * before)

    def test_mono_learns_one_curve_and_keeps_outputs_neutral(self):
        def render(x):
            level = (x @ np.array([0.30, 0.60, 0.10])) ** 1.6
            return np.repeat(level[..., None], 3, axis=-1)

        p = fit_curves([(self.rgb, render(self.rgb))], mono=True)
        self.assertEqual(len(p.curves), 1)
        other = self.rng.random((37, 41, 3), dtype=np.float32)
        original = other.copy()
        result = p.predict(other)
        self.assertEqual(result.shape, other.shape)
        np.testing.assert_array_equal(result[..., 0], result[..., 1])
        np.testing.assert_array_equal(result[..., 1], result[..., 2])
        np.testing.assert_array_equal(original, other)
        self.assertLess(abs(result - render(other)).mean(), abs(p.affine.predict(other) - render(other)).mean())

    def test_scene_balance_survives_repetition_of_one_scene(self):
        x = self.rgb[:500]
        y = x**1.5
        z = x**0.8
        balanced = fit_curves([(x, y), (x, z)], mono=False)
        duplicated = fit_curves([(np.tile(x, (9, 1)), np.tile(y, (9, 1))), (x, z)], mono=False)
        np.testing.assert_allclose(balanced.predict(self.rgb), duplicated.predict(self.rgb), atol=1e-10)

    def test_nonmonotone_targets_still_produce_bounded_monotone_curves(self):
        x = self.rgb.copy()
        y = x + 0.16 * np.sin(6 * np.pi * x)
        y[::11] = 1 - x[::11]
        p = fit_curves([(x, y.clip(0, 1))], mono=False)
        self.assertTrue((np.diff(p.curves, axis=1) >= 0).all())
        np.testing.assert_array_equal(p.curves[:, 0], 0.0)
        np.testing.assert_array_equal(p.curves[:, -1], 1.0)
        prediction = p.predict(np.array([[0.2, -2, 3], [0, 0, 0], [1, 1, 1]]))
        self.assertTrue(np.isfinite(prediction).all() and prediction.min() >= 0 and prediction.max() <= 1)

    def test_only_endpoints_and_unobserved_intervals(self):
        samples = np.array([[0.0] * 3, [1.0] * 3])
        p = fit_curves([(samples, samples)], mono=False)
        np.testing.assert_allclose(p.predict(self.rgb), self.rgb, atol=1e-12)
        self.assertEqual(p.predict(self.rgb[0]).shape, (3,))
        self.assertEqual(p.predict(self.rgb[:0]).shape, (0, 3))

    def test_no_training_arrays_retained_or_mutated(self):
        x, y = self.rgb.copy(), self.rgb**1.5
        p = fit_curves([(x, y)], mono=False)
        expected = p.predict(self.rgb)
        np.testing.assert_array_equal(x, self.rgb)
        np.testing.assert_array_equal(y, self.rgb**1.5)
        x.fill(0)
        y.fill(1)
        np.testing.assert_array_equal(p.predict(self.rgb), expected)

    def test_invalid_training_and_prediction_fail(self):
        with self.assertRaises(ValueError):
            fit_curves([], mono=True)
        with self.assertRaises(ValueError):
            fit_curves([(self.rgb, self.rgb[:-1])], mono=False)
        p = fit_curves([(self.rgb, self.rgb)], mono=True)
        with self.assertRaises(ValueError):
            p.predict([np.nan, 0.0, 0.0])


if __name__ == "__main__":
    unittest.main()
