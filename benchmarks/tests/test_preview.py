from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
from PIL import Image
from scipy.interpolate import RegularGridInterpolator

from fujibench import exchange, gallery, preview
from fujibench.__main__ import main


def recipe(**more):
    return dict(exchange.NEUTRAL, name="PRIVATE <script>", film_sim="Classic Chrome", kelvin=0) | more


class PreviewTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = preview.Catalog.bundled()

    def test_catalog_coverage_and_interpolation(self):
        self.assertEqual(set(exchange.FILMS.values()), set(self.cat.looks))
        x = np.random.default_rng(20).uniform(0, 1, (32, 9, 3)).astype("float32")
        x[0, :3] = [0, 0, 0], [1, 1, 1], [0, 1, .5]
        for slug in self.cat.looks:
            v = self.cat._tables[slug].reshape(33, 33, 33, 3)
            ref = RegularGridInterpolator((self.cat.axis,)*3, v)
            np.testing.assert_allclose(self.cat.render(x, slug), ref(x), rtol=0, atol=5e-7)
        out = io.StringIO()
        with redirect_stdout(out):
            main(["looks"])
        self.assertEqual(len(out.getvalue().splitlines()), 20)

    def test_damaged_bundles_rejected(self):
        root = preview.files("fujibench").joinpath("data")
        doc = root.joinpath("tables.json").read_bytes()
        for manifest in (doc, doc + b" "):
            with self.assertRaisesRegex(ValueError, "Unexpected"):
                preview.Catalog(manifest, b"damaged")

    def test_frame_contract_and_invalid_inputs(self):
        rgb = np.arange(18, dtype=np.float32).reshape(2, 3, 3)/17
        data = preview.encode_frame(rgb[:, ::-1])
        self.assertEqual(preview.HEADER.unpack_from(data), (b"FKCAM001", 3, 2))
        np.testing.assert_array_equal(np.frombuffer(data, "<f4", offset=16), rgb[:, ::-1].ravel())
        for invalid in [np.empty((0, 3, 3)), rgb[0], np.zeros((1, 16385, 3)),
                        rgb.astype("uint8"), rgb-.001, rgb+.001, np.full_like(rgb, np.nan)]:
            with self.assertRaises(ValueError):
                preview.encode_frame(invalid)
        with self.assertRaises(ValueError):
            self.cat.render(rgb, "../provia")

    def test_wrong_body_before_raw_decode(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(preview.rawpy, "imread") as imread:
            raf = Path(tmp)/"example.RAF"
            raf.write_bytes(b"FUJIFILMCCD-RAW " + bytes(12) + b"X100V" + bytes(27))
            with self.assertRaises(ValueError):
                preview.decode_camera(raf)
            imread.assert_not_called()

    def test_recipe_contract(self):
        for raw in [b'{}', b'{"x":1,"x":2}', b'\xef\xbb\xbf{}', b'[]',
                    json.dumps([recipe()]*8).encode(),
                    json.dumps(recipe(white_balance="Kelvin")).encode(),
                    json.dumps(recipe(highlight=True)).encode(),
                    json.dumps(recipe(film_sim="Invalid")).encode(),
                    json.dumps([recipe(), recipe(shadow=0.25)]).encode(),
                    json.dumps(recipe()).replace('"color": 0', '"color": 0e0').encode()]:
            with self.assertRaises(ValueError):
                exchange.parse(raw)
        for name, slug in exchange.FILMS.items():
            obj = recipe(film_sim=name)
            self.assertEqual(exchange.parse(json.dumps(obj).encode()), ("recipe", obj, [obj]))
            self.assertIn(slug, self.cat.looks)

    def test_recipe_gallery_deduplication_privacy_and_no_overwrite(self):
        rgb = np.full((18, 12, 3), .18, dtype=np.float32)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            photo, plan, out = root/"PRIVATE.RAF", root/"example.json", root/"result"
            photo.touch()
            plan.write_text(json.dumps([recipe(), recipe(wb_shift_r=1)]))
            with patch.object(gallery.discover, "_metadata", return_value=[(photo, {})]), \
                    patch.object(gallery.discover, "_raw_info", return_value=("X100VI", "1.31", 1)), \
                    patch.object(gallery, "decode_camera", return_value=rgb):
                summary = gallery.render(photo, out, recipe=plan, frame=True)
                with self.assertRaises(FileExistsError):
                    gallery.render(photo, out, recipe=plan)
            self.assertEqual(summary["simulations"], ["classic-chrome"])
            self.assertEqual(summary["recipe"]["looks"][1]["settingsOutsideMeasurement"], ["wb_shift_r"])
            self.assertIn("DR100", str(summary["warnings"]))
            self.assertFalse((out/"input.fkrgb").stat().st_mode & 0o077)
            self.assertNotIn("PRIVATE", (out/"summary.json").read_text())
            html = (out/"index.html").read_text()
            self.assertNotIn("PRIVATE", html)
            self.assertNotIn("https://", html)
            with Image.open(out/"classic-chrome.jpg") as im:
                self.assertFalse(im.getexif())
                self.assertEqual(im.size, (12, 18))
