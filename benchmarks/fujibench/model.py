"""Empirical color transforms between paired, encoded sRGB images.

Fit on matched flat patches from a fixed input pipeline and one target look.
The model has no exposure, image position, neighborhood or camera metadata.
It cannot reconstruct clipped highlights, demosaicing, grain or local contrast.

For scene s with n_s pairs, each pair starts with weight 1/(S n_s). The fit
uses a joint Huber loss on RGB root-mean-square error (absolute error for
monochrome), with a transition at 8/255. Each fit starts with least squares
and performs three reweighted solves. Outliers lose influence, even if all
samples in a scene are outliers. No held-out scenes enter these decisions.

The baseline fits [1, R-.5, G-.5, B-.5] with a ridge penalty toward identity
(or encoded sRGB luma for monochrome). The centered intercept has penalty
weight .001, each slope .00025. Monochrome targets use the weighted sum
.2126 R + .7152 G + .0722 B on encoded values, without linearizing.
The nonlinear fit learns a residual V
at 9^3 RGB grid points by trilinear interpolation. Its quadratic penalty is

    (.04 ||V||² + .12 sum_d ||D_d V||² + .8 sum_d ||D²_d V||²) / 9³

per output, where D and D² are first and second forward differences along
each grid axis, without padding. Shrinkage gives sparse regions a conservative
affine fallback. Curvature regularization suppresses cell-scale variation.
The final LUT stores clipped *absolute* outputs, indexed [red, green, blue].
Interpolation is continuous and piecewise trilinear, with no extrapolation.
"""

from dataclasses import dataclass, field

import numpy as np
from scipy import sparse
from scipy.ndimage import map_coordinates
from scipy.sparse.linalg import splu

_FORMAT = "fujibench.color-profile.v1"
_GRID = 9
_LUMA = np.array([0.2126, 0.7152, 0.0722])
_HUBER = 8.0 / 255


def _rgb_array(value):
    array = np.asarray(value)
    if array.ndim < 1 or array.shape[-1] != 3 or array.dtype.kind not in "fiu":
        raise ValueError("Expected real numeric RGB triples.")
    return array


def _features(rgb):
    return np.column_stack((np.ones(len(rgb)), rgb - 0.5))


def _samples(scenes, mono):
    if not scenes:
        raise ValueError("Supply at least one training scene.")
    inputs, targets, weights = [], [], []
    for source, target in scenes:
        x, y = _rgb_array(source), _rgb_array(target)
        if x.ndim != 2 or x.shape != y.shape or len(x) == 0:
            raise ValueError("Each scene needs matching, nonempty (N, 3) arrays.")
        for a in (x, y):
            if not np.isfinite(a).all() or a.min() < 0 or a.max() > 1:
                raise ValueError("Training samples must be finite sRGB in [0, 1].")
        inputs.append(x.astype(np.float64, copy=False))
        targets.append(y @ _LUMA[:, None] if mono else y.astype(np.float64, copy=False))
        weights.append(np.full(len(x), 1.0 / (len(x) * len(scenes))))
    return np.concatenate(inputs), np.concatenate(targets), np.concatenate(weights)


def _robust_fit(design, target, weights, penalty, prior):
    """Weighted ridge solves around a fixed prior, one shared weight per RGB pair."""
    centered = target - design @ prior
    current = weights
    for step in range(4):
        if sparse.issparse(design):
            weighted = design.multiply(current[:, None]).tocsr()
            system = (design.T @ weighted + penalty).tocsc()
            delta = splu(system).solve(weighted.T @ centered)
        else:
            weighted = design * current[:, None]
            delta = np.linalg.solve(design.T @ weighted + penalty, weighted.T @ centered)
        if step < 3:
            residual = design @ delta - centered
            rms = np.sqrt(np.mean(residual**2, axis=1))
            current = weights * (_HUBER / np.maximum(rms, _HUBER))
    return prior + delta


def _trilinear(rgb):
    """One sparse row per input, eight corner weights. Blue varies fastest."""
    pos = rgb * (_GRID - 1)
    lo = np.minimum(pos.astype(np.int32), _GRID - 2)
    frac = pos - lo
    stride = np.array([_GRID**2, _GRID, 1], dtype=np.int32)
    first = lo @ stride
    corners = np.indices((2, 2, 2), dtype=np.int32).reshape(3, 8).T
    cols = first[:, None] + (corners @ stride)
    values = np.ones(cols.shape)
    for axis in range(3):
        t = frac[:, axis, None]
        values *= np.where(corners[:, axis], t, 1 - t)
    rows = np.arange(0, 8 * (len(rgb) + 1), 8)
    return sparse.csr_matrix((values.ravel(), cols.ravel(), rows), shape=(len(rgb), _GRID**3))


def _smoothness():
    # Row-major flattening turns each one-dimensional difference penalty into
    # one term of a Kronecker sum. The endpoints have no fictitious neighbours.
    n = _GRID
    first = sparse.diags([-1, 1], [0, 1], shape=(n - 1, n), dtype=np.float64)
    second = sparse.diags([1, -2, 1], [0, 1, 2], shape=(n - 2, n), dtype=np.float64)
    axis = 0.12 * (first.T @ first) + 0.8 * (second.T @ second)
    total = sparse.kronsum(axis, sparse.kronsum(axis, axis))
    return (total + 0.04 * sparse.eye(n**3)) / n**3


def _grid(size):
    return np.indices((size,) * 3, dtype=np.float64).reshape(3, -1).T / (size - 1)


def _shape(method, mono):
    dims = (4,) if method == "affine" else (_GRID,) * 3
    return dims + (1 if mono else 3,)


def _options(method, mono):
    if type(method) is not str or method not in ("affine", "lut") or type(mono) is not bool:
        raise ValueError("Select 'affine' or 'lut' and a boolean mono flag.")


@dataclass(frozen=True, slots=True, eq=False)
class Profile:
    """A fixed, data-only transform. Use the same encoded input stage at inference."""

    method: str
    mono: bool
    values: np.ndarray = field(repr=False)

    def __post_init__(self):
        _options(self.method, self.mono)
        shape = _shape(self.method, self.mono)
        values = np.asarray(self.values)
        if values.shape != shape or values.dtype.kind not in "fiu":
            raise ValueError("Wrong profile dimensions or nonnumeric coefficients.")
        values = np.array(values, dtype=np.float64, copy=True, order="C")
        if not np.isfinite(values).all() or np.abs(values).max() > 128:
            raise ValueError("Invalid profile coefficients.")
        if self.method == "lut" and (values.min() < 0 or values.max() > 1):
            raise ValueError("LUT outputs must be in [0, 1].")
        values.setflags(write=False)
        object.__setattr__(self, "values", values)

    def predict(self, rgb):
        """Map (..., 3) to (..., 3), clipping finite input and output to [0, 1]."""
        array = _rgb_array(rgb)
        flat = array.reshape(-1, 3)
        dtype = np.float32 if array.dtype == np.float32 else np.float64
        out = np.empty(flat.shape, dtype=dtype)
        # Bound scratch space independently of the pixel count.
        for start in range(0, len(flat), 65536):
            chunk = slice(start, start + 65536)
            x = flat[chunk]
            if not np.isfinite(x).all():
                raise ValueError("RGB inputs must be finite.")
            x = np.clip(x, 0, 1).astype(np.float64, copy=False)
            if self.method == "affine":
                out[chunk] = np.clip(_features(x) @ self.values, 0, 1)
            else:
                coords = x.T * (_GRID - 1)
                for channel in range(self.values.shape[-1]):
                    out[chunk, channel] = map_coordinates(
                        self.values[..., channel], coords, order=1, mode="nearest", prefilter=False
                    )
                if self.mono:
                    out[chunk, 1:] = out[chunk, :1]
        np.clip(out, 0, 1, out=out)
        return out.reshape(array.shape)

    def to_dict(self):
        return {"format": _FORMAT, "method": self.method, "mono": self.mono,
                "space": "srgb", "values": self.values.tolist()}

    @classmethod
    def from_dict(cls, obj):
        if type(obj) is not dict or set(obj) != {"format", "method", "mono", "space", "values"}:
            raise ValueError("Expected exactly the v1 profile fields.")
        if obj["format"] != _FORMAT or obj["space"] != "srgb":
            raise ValueError("Unsupported profile format or color space.")
        _options(obj["method"], obj["mono"])
        # Reject bool, strings and ragged or oversized payloads before numeric coercion.
        shape = _shape(obj["method"], obj["mono"])

        def check(node, dims):
            if not dims:
                if type(node) not in (int, float) or not -128 <= node <= 128:
                    raise ValueError("Invalid profile coefficient.")
                return
            if type(node) is not list or len(node) != dims[0]:
                raise ValueError("Invalid profile dimensions.")
            for child in node:
                check(child, dims[1:])

        check(obj["values"], shape)
        return cls(obj["method"], obj["mono"], obj["values"])

    def cube(self, size=33):
        """Export a red-fastest .cube for encoded sRGB.

        With trilinear sampling, sizes 9, 17, 33 and 65 preserve the fitted
        LUT up to rounding. Other sizes and clipped affine transforms are
        sampled approximations. Keep the input stage and color space fixed.
        """
        if type(size) is not int or not 2 <= size <= 65:
            raise ValueError("Cube size must be an integer from 2 to 65.")
        rows = self.predict(_grid(size)[:, ::-1])
        header = ['TITLE "FujiBench sRGB"', f"LUT_3D_SIZE {size}",
                  "DOMAIN_MIN 0 0 0", "DOMAIN_MAX 1 1 1"]
        return "\n".join(header + ["%.9f %.9f %.9f" % tuple(row) for row in rows]) + "\n"


def fit(scenes: list[tuple[np.ndarray, np.ndarray]], *, mono: bool, method: str = "lut") -> Profile:
    """Fit one look to paired flat patches, giving each scene equal initial mass."""
    _options(method, mono)
    rgb, target, weights = _samples(scenes, mono)
    slopes = _LUMA[:, None] if mono else np.eye(3)
    prior = np.vstack((np.full((1, slopes.shape[1]), 0.5), slopes))
    affine = _robust_fit(_features(rgb), target, weights, np.diag([0.001] + [0.00025] * 3), prior)
    if method == "affine":
        return Profile(method, mono, affine)
    base = _features(_grid(_GRID)) @ affine
    fitted = _robust_fit(_trilinear(rgb), target, weights, _smoothness(), base)
    return Profile(method, mono, np.clip(fitted, 0, 1).reshape((_GRID,) * 3 + (-1,)))
