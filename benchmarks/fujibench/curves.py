"""Compare a 3D LUT with affine color correction plus independent tone curves.

Fit only on the supplied training scenes. After the shared robust affine fit,
each channel gets a monotone piecewise-linear remapping in encoded sRGB.
Monochrome uses one curve, fitted to the same scalar target as the affine fit.
The curves cannot change a channel according to another channel's intensity.

At each of 33 equally spaced knots, estimate the mean *residual* (target
minus affine output). Split each sample's weight between its two neighboring
knots by linear distance. This preserves an identity response even for uneven
sampling within a bin. Regularize each estimate with a zero-residual prior
of mass 0.02/33, relative to total original sample mass 1. Project the occupied
interior knot outputs onto nondecreasing values by weighted least squares.
Hold endpoints at 0 and 1 and bridge empty stretches by linear interpolation.
One robust refit discounts residuals above 8/255 from the initial curve.
"""

from dataclasses import dataclass

import numpy as np
from scipy.optimize import isotonic_regression

from .model import Profile, _samples, fit

_KNOTS = np.linspace(0.0, 1.0, 33)
_PRIOR = 0.02 / len(_KNOTS)
_HUBER = 8.0 / 255


def _curve(x, y, weights):
    last = len(_KNOTS) - 1
    position = x * last
    left = np.minimum(position.astype(np.intp), last - 1)
    fraction = position - left

    def accumulate(values):
        lower = np.bincount(left, weights=values * (1 - fraction), minlength=last + 1)
        upper = np.bincount(left + 1, weights=values * fraction, minlength=last + 1)
        return lower + upper

    def project(w):
        mass = accumulate(w)
        use = mass > 0
        use[0] = use[-1] = False
        if not use.any():
            return _KNOTS.copy()
        strength = mass[use] + _PRIOR
        estimates = _KNOTS[use] + accumulate(w * (y - x))[use] / strength
        fitted = isotonic_regression(estimates, weights=strength).x
        return np.interp(_KNOTS, np.r_[0, _KNOTS[use], 1], np.r_[0, fitted.clip(0, 1), 1])

    first = project(weights)
    error = np.abs(y - np.interp(x, _KNOTS, first))
    return project(weights * (_HUBER / np.maximum(error, _HUBER)))


@dataclass(frozen=True, slots=True, eq=False)
class CurveProfile:
    """Only the affine transform and fitted knot outputs survive training."""

    affine: Profile
    curves: np.ndarray

    def predict(self, rgb):
        out = self.affine.predict(rgb)
        pixels = out.reshape(-1, 3)
        for start in range(0, len(pixels), 65536):
            block = pixels[start:start + 65536]
            for channel, values in enumerate(self.curves):
                block[:, channel] = np.interp(block[:, channel], _KNOTS, values)
            if self.affine.mono:
                block[:, 1:] = block[:, :1]
        return out


def fit_curves(scenes: list[tuple[np.ndarray, np.ndarray]], *, mono: bool) -> CurveProfile:
    """Fit a channel-wise comparison model with equal initial mass per scene."""
    affine = fit(scenes, mono=mono, method="affine")
    source, target, weights = _samples(scenes, mono)
    base = affine.predict(source)
    curves = np.stack([_curve(base[:, i], target[:, i], weights) for i in range(target.shape[1])])
    curves.setflags(write=False)
    return CurveProfile(affine, curves)
