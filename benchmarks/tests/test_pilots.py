"""Check synthetic pilot geometry and stimuli without images or a camera."""
from collections import Counter
from itertools import combinations
import json
import unittest

from fujibench.pilots import pilots
from fujibench.sensor import codes


def center(patch):
    x0, y0, x1, y1 = patch["sample"]
    return ((x0 + x1) // 2, (y0 + y1) // 2)


class PilotTests(unittest.TestCase):
    def setUp(self):
        self.pages = pilots()
        self.geometry, self.flat, self.tone = self.pages

    def test_reproducible_independent_serializable_pages(self):
        self.assertEqual([p["id"] for p in self.pages], ["geometry", "flat", "tone-edge"])
        self.assertEqual(json.loads(json.dumps(self.pages, allow_nan=False)), pilots())
        self.geometry["patches"][0]["codes"][0] = -1
        self.assertNotEqual(self.pages, pilots())

    def test_disjoint_sensor_boxes_complete_tiles_and_integer_codes(self):
        ids = set()
        for page in self.pages:
            for rgb in [page["background"], *(p["codes"] for p in page["patches"])]:
                self.assertIsInstance(rgb, list)
                self.assertEqual(len(rgb), 3)
                self.assertTrue(all(type(v) is int and 1023 <= v <= 16383 for v in rgb))
            for p in page["patches"]:
                self.assertNotIn(p["id"], ids)
                ids.add(p["id"])
                self.assertTrue(p["role"])
                self.assertTrue(all(type(c) is int and c % 6 == 0
                                    for c in p["patch"] + p["sample"]))
                x0, y0, x1, y1 = p["patch"]
                u0, v0, u1, v1 = p["sample"]
                self.assertTrue(96 <= x0 < u0 < u1 < x1 <= 7656, p["id"])
                self.assertTrue(78 <= y0 < v0 < v1 < y1 <= 5118, p["id"])
            for a, b in combinations(page["patches"], 2):
                x0, y0, x1, y1 = a["patch"]
                u0, v0, u1, v1 = b["patch"]
                self.assertTrue(x1 <= u0 or u1 <= x0 or y1 <= v0 or v1 <= y0,
                                (a["id"], b["id"]))

    def test_distinct_corner_counts_and_channel_order(self):
        corners = Counter()
        channels = []
        for p in self.geometry["patches"]:
            x, y = center(p)
            if p["role"] == "fiducial":
                self.assertGreater(abs(x - 3876), 3000)
                self.assertGreater(abs(y - 2598), 1800)
                self.assertGreater(p["codes"][1], self.geometry["background"][1])
                corners[x > 3876, y > 2598] += 1
            if p["role"] == "channel":
                channels.append((x, p["codes"]))
        self.assertEqual(corners, {(False, False): 1, (True, False): 2,
                                   (True, True): 3, (False, True): 4})
        self.assertEqual([rgb for _, rgb in sorted(channels)],
                         [codes([.7 if i == c else .06 for i in range(3)]) for c in range(3)])

    def test_uniform_flat_field_and_shared_neutral_controls(self):
        neutral = codes([.18] * 3)
        self.assertEqual(self.flat["background"], neutral)
        self.assertTrue(all(p["role"] == "neutral" for p in self.flat["patches"]))
        points = {center(p) for p in self.flat["patches"]}
        self.assertEqual(len(points), 25)
        self.assertIn((3876, 2598), points)
        self.assertEqual(points, {(7752 - x, 5196 - y) for x, y in points})
        for page in self.pages:
            controls = [p for p in page["patches"] if p["role"] == "neutral"]
            self.assertIn((3876, 2598), [center(p) for p in controls])
            self.assertTrue(all(p["codes"] == neutral for p in controls))

    def test_ramps_reverse_by_position_and_repeat_the_same_linear_levels(self):
        expected = [codes([i / 20] * 3) for i in range(21)]
        for side, axis, descending in (("top", 0, False), ("bottom", 0, True),
                                       ("left", 1, False), ("right", 1, True)):
            ramp = [p for p in self.tone["patches"] if p["id"].startswith(f"tone-{side}-")]
            ramp.sort(key=lambda p: center(p)[axis], reverse=descending)
            self.assertEqual([p["codes"] for p in ramp], expected)

    def test_touching_steps_in_both_directions_on_each_axis(self):
        edges = {p["id"]: p for p in self.tone["patches"] if p["role"] == "edge"}
        for axis, name in enumerate("xy"):
            for direction in ("up", "down"):
                first, last = [edges[f"edge-{name}-{direction}-{i}"] for i in range(2)]
                self.assertEqual(first["patch"][axis + 2], last["patch"][axis])
                self.assertEqual(first["patch"][1 - axis::2], last["patch"][1 - axis::2])
                for a, b in zip(first["codes"], last["codes"]):
                    self.assertTrue(a < b if direction == "up" else a > b)


if __name__ == "__main__":
    unittest.main()
