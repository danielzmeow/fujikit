"""Numerical tests on synthetic signals. They measure no camera's fidelity."""
import copy
import json
import unittest

import numpy as np

from fujibench.model import Profile, fit


def nonlinear(rgb):
    # A smooth S-curve and mild channel mixing. Does not model any real film.
    mixed = 0.85 * rgb + 0.15 * np.roll(rgb, 1, axis=-1)
    return mixed - 0.10 * np.sin(2 * np.pi * mixed)


def interpolate(cube, rgb):
    """Independent .cube reader. Each line advances R, then G, then B."""
    size = int(cube.splitlines()[1].split()[1])
    entries = np.loadtxt(cube.splitlines()[4:])
    assert entries.shape == (size**3, 3)
    scaled = rgb * (size - 1)
    lower = np.minimum(scaled.astype(int), size - 2)
    result = np.zeros_like(rgb)
    for corner in np.ndindex((2, 2, 2)):
        r, g, b = (lower + corner).T
        fraction = 1 - np.abs(scaled - lower - corner)
        result += np.prod(fraction, axis=1)[:, None] * entries[r + size * g + size**2 * b]
    return result


class ModelTests(unittest.TestCase):
    def setUp(self):
        self.rng = np.random.default_rng(45)
        self.x = self.rng.random((600, 3))

    def test_identity_handles_boundaries_shapes_and_chunking(self):
        image = self.rng.random((257, 257, 3), dtype=np.float32)
        image[0, 0] = (-0.2, 0.5, 1.2)
        for method in ("affine", "lut"):
            profile = fit([(self.x, self.x)], mono=False, method=method)
            np.testing.assert_allclose(profile.predict(image), image.clip(0, 1), atol=1e-7)
            self.assertEqual(profile.predict(image[0, 0]).shape, (3,))
            self.assertEqual(profile.predict(image[:0]).shape, (0, 257, 3))
            for sample in (np.zeros(3), np.ones(3)):
                np.testing.assert_allclose(profile.predict(sample), sample, atol=1e-12)

    def test_balancing_does_not_depend_on_scene_size_or_order(self):
        x = self.x * 0.8 + 0.1
        high, low = x + 0.02, x - 0.02
        repeated = np.tile(x, (12, 1))
        for method in ("affine", "lut"):
            a = fit([(x, high), (x, low)], mono=False, method=method)
            b = fit([(repeated, repeated - 0.02), (x, high)], mono=False, method=method)
            np.testing.assert_allclose(a.predict(x), b.predict(x), atol=1e-11)
            np.testing.assert_allclose(a.predict(x), x, atol=1e-11)

    def test_outliers_do_not_drive_the_fit(self):
        x = self.x * 0.4 + 0.3
        target = x.copy()
        target[::10] = 1
        for method in ("affine", "lut"):
            profile = fit([(x, target)], mono=False, method=method)
            self.assertLess(np.mean(abs(profile.predict(x) - x)), 0.012)

    def test_nonlinear_curve_improves_on_affine_for_unseen_synthetic_points(self):
        scenes = []
        for count in (200, 600, 900, 400, 800):
            x = self.rng.random((count, 3))
            scenes.append((x, nonlinear(x)))
        other = self.rng.random((1000, 3))
        baseline = fit(scenes, mono=False, method="affine")
        lut = fit(scenes, mono=False)
        expected = nonlinear(other)
        mae = lambda p: np.abs(p.predict(other) - expected).mean()
        self.assertLess(mae(lut), 0.55 * mae(baseline))
        self.assertEqual(lut.to_dict(), fit(scenes, mono=False).to_dict())

    def test_mono_learns_from_all_input_channels_and_returns_neutral_output(self):
        luma = self.x @ np.array([0.45, 0.45, 0.1])
        goals = np.column_stack([luma] * 3)
        for method in ("affine", "lut"):
            profile = fit([(self.x, goals)], mono=True, method=method)
            pred = profile.predict(self.x)
            np.testing.assert_array_equal(pred[:, 0], pred[:, 1])
            np.testing.assert_array_equal(pred[:, 1], pred[:, 2])
            self.assertLess(np.mean(abs(pred - goals)), 0.004)

    def test_tiny_singular_inputs_stay_bounded_and_continuous(self):
        rgb = np.array([[0.4, 0.4, 0.4]])
        boundary = np.array([0.5, 0.25, 0.875])
        for method in ("affine", "lut"):
            p = fit([(rgb, rgb + 0.1)], mono=False, method=method)
            pred = p.predict(self.x)
            self.assertTrue(np.isfinite(pred).all() and pred.min() >= 0 and pred.max() <= 1)
            np.testing.assert_allclose(p.predict(boundary - 1e-8), p.predict(boundary + 1e-8), atol=1e-6)

    def test_serialization_preserves_each_model(self):
        for mono in (False, True):
            for method in ("affine", "lut"):
                profile = fit([(self.x, nonlinear(self.x))], mono=mono, method=method)
                loaded = Profile.from_dict(json.loads(json.dumps(profile.to_dict(), allow_nan=False)))
                np.testing.assert_array_equal(loaded.predict(self.x), profile.predict(self.x))

    def test_cube_matches_off_grid_and_endpoint_predictions(self):
        samples = np.vstack([self.x, np.eye(3), np.ones(3), np.zeros(3)])
        for mono in (False, True):
            p = fit([(self.x, nonlinear(self.x))], mono=mono)
            cube = p.cube()
            self.assertIn("LUT_3D_SIZE 33\n", cube)
            np.testing.assert_allclose(interpolate(cube, samples), p.predict(samples), atol=1e-8)
        for size in (1, 10000, 2.2, True):
            with self.assertRaises(ValueError):
                p.cube(size)

    def test_rejects_invalid_inputs(self):
        x = self.x
        for invalid in (x[:0], x[:1], x[:, :2], x.ravel(), x * 2, -x,
                        np.full_like(x, np.inf), np.full_like(x, np.nan)):
            with self.assertRaises(ValueError):
                fit([(x, invalid)], mono=False)
        with self.assertRaises(ValueError):
            fit([], mono=False)
        with self.assertRaises(ValueError):
            fit([(x[:0], x[:0])], mono=False)
        with self.assertRaises(ValueError):
            fit([(x, x)], mono=False, method="unknown")
        p = fit([(x, x)], mono=False)
        for invalid in (x[:, :2], np.full_like(x, np.nan), np.full_like(x, np.inf)):
            with self.assertRaises(ValueError):
                p.predict(invalid)

    def test_rejects_corrupt_or_unsupported_profiles(self):
        p = fit([(self.x, self.x)], mono=False)
        original = p.to_dict()
        for change in ({"format": "v2"}, {"extra": 1}, {"space": "linear"},
                       {"method": "affine"}, {"mono": 0}, {"mono": True}, {"values": []}):
            with self.assertRaises(ValueError):
                Profile.from_dict(original | change)
        for value in (-1, 1.1, np.nan, np.inf, "0", True, None, 10**1000):
            damaged = copy.deepcopy(original)
            damaged["values"][0][0][0][0] = value
            with self.assertRaises(ValueError):
                Profile.from_dict(damaged)


if __name__ == "__main__":
    unittest.main()
