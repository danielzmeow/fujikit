"""Synthetic sensor controls for checking geometry, flat fields, tone and edges.

Layout units are complete 6×6 sensor tiles relative to the safe canvas. Output
boxes are [left, top, right, bottom) in full, unrotated sensor pixels. All levels
are white-balanced linear camera RGB before sensor.codes applies headroom.
"""
from .sensor import codes


def _gray(level):
    return [level] * 3


def _box(x, y, width, height):
    """Center a rectangle on a tile boundary inside the 1260×840 tile canvas."""
    cx, cy = 96 + 6 * x, 78 + 6 * y
    return [cx - 3 * width, cy - 3 * height, cx + 3 * width, cy + 3 * height]


def _patch(key, role, x, y, w, h, rgb):
    return {"id": key, "role": role, "patch": _box(x, y, w, h),
            "sample": _box(x, y, 16, 16), "codes": codes(rgb)}


def _geometry():
    patches = []
    # Count bright squares clockwise from top left. The count and order
    # distinguish rotations and reflections even after monochrome rendering.
    corners = (("tl", 1, 1), ("tr", -1, 1), ("br", -1, -1), ("bl", 1, -1))
    for count, (corner, sx, sy) in enumerate(corners, 1):
        for i in range(count):
            x = 630 - sx * (584 - 52 * (i % 2))
            y = 420 - sy * (374 - 52 * (i // 2))
            patches.append(_patch(f"corner-{corner}-{i}", "fiducial", x, y, 40, 40, _gray(.9)))
    for name, x, y in (("left", 46, 420), ("right", 1214, 420), ("center", 630, 420),
                       ("top", 630, 46), ("bottom", 630, 794)):
        patches.append(_patch(f"axis-{name}", "neutral", x, y, 64, 64, _gray(.18)))
    # Channel ordering is a separate check from orientation.
    for i, channel in enumerate("rgb"):
        rgb = [.06] * 3
        rgb[i] = .7
        patches.append(_patch(f"channel-{channel}", "channel", 510 + 120 * i, 300, 80, 80, rgb))
    return {"id": "geometry", "background": codes(_gray(.035)), "patches": patches}


def _flat():
    # No steps, gaps or borders. These patches mark measurement sites only.
    patches = [_patch(f"flat-{row}-{col}", "neutral", 42 + 294 * col, 36 + 192 * row,
                      60, 60, _gray(.18)) for row in range(5) for col in range(5)]
    return {"id": "flat", "background": codes(_gray(.18)), "patches": patches}


def _tone_edge():
    patches = []
    # Each step appears in four locations. Opposed directions help separate
    # spatial bias from level response. The numeric suffix always names the level.
    for i in range(21):
        for side, x, y, w, h in (
            ("top", 150 + 48 * i, 66, 48, 60), ("bottom", 1110 - 48 * i, 774, 48, 60),
            ("left", 66, 140 + 28 * i, 60, 28), ("right", 1194, 700 - 28 * i, 60, 28),
        ):
            patches.append(_patch(f"tone-{side}-{i:02d}", "tone", x, y, w, h, _gray(i / 20)))

    # Take plateau measurements at the centers. For an edge profile, trace
    # between the two sample centers across the shared boundary, with no gap.
    for axis, x, y in (("x", 414, 282), ("y", 846, 282)):
        for direction, levels, dy in (("up", (.04, .86), 0), ("down", (.86, .04), 276)):
            for side, level in enumerate(levels):
                offset = 2 * side - 1
                if axis == "x":
                    box = (x + offset * 63, y + dy, 126, 168)
                else:
                    box = (x, y + dy + offset * 48, 168, 96)
                patches.append(_patch(f"edge-{axis}-{direction}-{side}", "edge", *box, _gray(level)))
    for i, x in enumerate((198, 630, 1062)):
        for j, y in enumerate((156, 420, 684)):
            patches.append(_patch(f"control-{j}-{i}", "neutral", x, y, 48, 48, _gray(.18)))
    return {"id": "tone-edge", "background": codes(_gray(.18)), "patches": patches}


def pilots() -> list[dict]:
    """Return independent page specifications. No image or camera access."""
    return [_geometry(), _flat(), _tone_edge()]
