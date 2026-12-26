"""Synthetic fixtures only. No RAWs, devices or example photographs."""

from collections import Counter, defaultdict
from itertools import product
import json
import os
from pathlib import Path
import tempfile
import unittest

from PIL import Image

from fujibench.charts import _check_preview, plan, samples


class ChartTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.dest = Path(tmp.name) / "charts"
        cls.summary = plan(cls.dest)
        cls.manifest = json.loads((cls.dest / "manifest.json").read_text())
        cls.pages = cls.manifest["pages"]

    def test_summary_and_reproducibility(self):
        self.assertEqual(self.summary, {"synthetic": True, "charts": 4, "train": 729,
                                        "holdout": 512, "controls": 22, "repeats": 1459,
                                        "checked": 2722})
        self.assertEqual(self.manifest["format"], "fujibench.charts.v1")
        self.assertTrue(self.manifest["synthetic"])
        self.assertIn("SYNTHETIC", self.manifest["warning"])
        paths = {"manifest.json"} | {f"synthetic-{s}-{p}.png" for s in ("train", "holdout")
                                     for p in ("a", "b")}
        self.assertEqual({p.name for p in self.dest.iterdir()}, paths)
        again = self.dest.parent / "again"
        self.assertEqual(plan(again), self.summary)
        for name in paths:
            self.assertEqual((again / name).read_bytes(), (self.dest / name).read_bytes())

    def test_distinct_training_holdout_and_control_colors(self):
        colors = defaultdict(set)
        for page in self.pages:
            for p in page["patches"]:
                self.assertIn(p["role"], (page["split"], "neutral", "edge"))
                colors[p["role"]].add(tuple(p["rgb"]))
        train = [0, 32, 64, 96, 128, 159, 191, 223, 255]
        holdout = [16, 48, 80, 112, 143, 175, 207, 239]
        self.assertEqual(colors["train"], set(product(train, repeat=3)))
        self.assertEqual(colors["holdout"], set(product(holdout, repeat=3)))
        self.assertTrue(colors["train"].isdisjoint(colors["holdout"]))
        self.assertEqual(len(colors["neutral"]), 16)
        self.assertEqual(len(colors["edge"]), 6)
        self.assertEqual(len(set().union(*colors.values())), sum(map(len, colors.values())))

    def test_repeat_ids_and_positions(self):
        ids, colors, positions = set(), {}, defaultdict(list)
        for page in self.pages:
            for p in page["patches"]:
                self.assertNotIn(p["id"], ids)
                ids.add(p["id"])
                key = p["sample_id"]
                self.assertEqual(colors.setdefault(key, p["rgb"]), p["rgb"])
                if p["role"] == page["split"]:
                    positions[key].append((page["placement"], p["column"] // 18))
        self.assertEqual(len(ids), self.summary["checked"])
        self.assertEqual(len(colors), 729 + 512 + 22)
        self.assertEqual(len(positions), 729 + 512)
        for pair in positions.values():
            self.assertEqual(sorted(p for p, _ in pair), ["a", "b"])
            self.assertEqual(sorted(half for _, half in pair), [0, 1])

    def test_samples_exclude_controls_and_duplicates(self):
        train = samples(self.manifest, "train")
        holdout = samples(self.manifest, "holdout")
        self.assertEqual(train, list(product(self.manifest["train_levels"], repeat=3)))
        self.assertEqual(holdout, list(product(self.manifest["holdout_levels"], repeat=3)))
        self.assertEqual(len(set(train + holdout)), 729 + 512)
        with self.assertRaises(ValueError):
            samples(self.manifest, "edge")

    def test_reject_incomplete_repeats_and_leaked_holdout(self):
        def fresh():
            return json.loads((self.dest / "manifest.json").read_text())

        incomplete = fresh()
        incomplete["pages"][1]["patches"].pop()
        wrong_box = fresh()
        wrong_box["pages"][0]["patches"][-1]["sample"][0] += 1
        leaked = fresh()
        for page in leaked["pages"][2:]:
            page["patches"][-1]["rgb"] = leaked["pages"][0]["patches"][-1]["rgb"]
        moved = fresh()
        moved["pages"][-1]["patches"][-1]["role"] = "train"
        for m in (incomplete, wrong_box, leaked, moved, {}, None):
            with self.assertRaises(ValueError):
                samples(m, "train")

    def test_geometry_and_touching_edges(self):
        g = self.manifest["geometry"]
        self.assertEqual((g["width"], g["height"]), (2160, 1440))
        for page in self.pages:
            cells, grays, edges = set(), Counter(), defaultdict(list)
            with Image.open(self.dest / page["preview"]) as im:
                self.assertEqual(im.size, (g["width"], g["height"]))
                for p in page["patches"]:
                    x, y = p["column"], p["row"]
                    self.assertNotIn((x, y), cells)
                    cells.add((x, y))
                    self.assertTrue(0 <= x < g["columns"] and 0 <= y < g["rows"])
                    x0, y0 = x * g["pitch"], g["top"] + y * g["pitch"]
                    left, top, right, bottom = p["patch"]
                    self.assertTrue(x0 <= left < right <= x0 + g["pitch"] <= im.width)
                    self.assertTrue(y0 <= top < bottom <= y0 + g["pitch"] <= im.height)
                    self.assertEqual(p["sample"], [x0 + 20, y0 + 20, x0 + 40, y0 + 40])
                    with im.crop(p["patch"]) as block:
                        self.assertEqual(block.getcolors(), [((right - left) * (bottom - top),
                                                              tuple(p["rgb"]))])
                    if p["role"] == "neutral":
                        self.assertEqual(len(set(p["rgb"])), 1)
                        grays[p["sample_id"]] += 1
                    if p["role"] == "edge":
                        edges[p["pair"]].append(p)
            self.assertEqual(list(grays.values()), [3] * 16)
            self.assertEqual(Counter(pair[0]["axis"] for pair in edges.values()), {"x": 3, "y": 3})
            for a, b in edges.values():
                self.assertEqual((a["side"], b["side"]), (0, 1))
                self.assertNotEqual(a["rgb"], b["rgb"])
                dx = 60 if a["axis"] == "x" else 0
                self.assertEqual(b["patch"], [v + delta for v, delta in
                                              zip(a["patch"], [dx, 60 - dx] * 2)])

    def test_readback_rejects_damage_or_wrong_page(self):
        a, b = self.pages[:2]
        path = self.dest / a["preview"]
        damage = self.dest.parent / "damaged.png"
        with Image.open(path) as im:
            x, y = a["patches"][-1]["sample"][:2]
            r, g, blue = im.getpixel((x, y))
            im.putpixel((x, y), (255 - r, g, blue))
            im.save(damage)
        with self.assertRaisesRegex(ValueError, "mismatch"):
            _check_preview(damage, a)
        with self.assertRaisesRegex(ValueError, "mismatch"):
            _check_preview(path, b)

    def test_fresh_dest_only(self):
        with self.assertRaises(FileExistsError):
            plan(self.dest)
        if os.name == "posix":
            for path in (self.dest, *self.dest.iterdir()):
                self.assertEqual(path.stat().st_mode & 0o077, 0)
            link = self.dest.parent / "link"
            target = self.dest.parent / "absent"
            link.symlink_to(target)
            with self.assertRaises(FileExistsError):
                plan(link)
            self.assertFalse(target.exists())
