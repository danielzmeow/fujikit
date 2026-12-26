from base64 import b64decode
from io import BytesIO
from pathlib import Path
import re
import tempfile
import unittest

import numpy as np
from numpy.testing import assert_allclose
from PIL import Image

from fujibench.report import write_check, write_report, write_sheet


def _summary():
    return {"looks": {"sample-look": {
        "metric": "ΔE2000", "pairs": 20, "groups": 8, "excluded": 2, "coverage": .375,
        "base": 6.5, "affine": 3.5, "lut": 2.3, "p95": 5.87,
        "settings": {"serial": "hidden-serial"}, "target": "/hidden/target.jpg",
    }}, "raw": "/hidden/input.raf", "debug": "<script>alert(0)</script>"}


def _example():
    pixels = np.broadcast_to(np.eye(3)[:, None, None, :], (3, 780, 520, 3))
    return ("sample-look", 7, *pixels)


class ReportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.page = Path(directory.name) / "report.html"

    def test_new_photo_sheet_consumes_each_frame_before_the_next(self):
        def frames():
            source = np.zeros((12, 16, 3))
            yield source, [source + .2, source + .4]
            source.fill(1)  # Reuse the buffer to detect eager collection.
            yield source, [source - .2, source - .4]

        looks = ['Light & "cool"', "<warm>"]
        write_sheet(self.page, looks, frames())
        html = self.page.read_text(encoding="utf-8")
        self.assertEqual(self.page.stat().st_mode & 0o077, 0)
        self.assertIn("Offline contact sheet", html)
        self.assertIn("Private · Approximate previews", html)
        self.assertIn("Frame 2", html)
        self.assertNotRegex(html, r"Camera reference|Synthetic reference|p95|coverage|<warm>|<script")
        self.assertEqual(re.findall("<figcaption>(.*?)</figcaption>", html),
                         ["Decoded input", "Light &amp; &quot;cool&quot;", "&lt;warm&gt;"] * 2)
        payloads = re.findall(r'src="data:image/jpeg;base64,([^"]+)"', html)
        self.assertEqual(len(payloads), 6)
        for payload, value in zip(payloads, (0, 51, 102, 255, 204, 153)):
            with Image.open(BytesIO(b64decode(payload, validate=True))) as image:
                assert_allclose(np.asarray(image), value, atol=2)
        with self.assertRaises(FileExistsError):
            write_sheet(self.page, looks, frames())
        self.assertEqual(self.page.read_text(encoding="utf-8"), html)

    def test_invalid_or_interrupted_sheet_cleanup(self):
        rgb = np.ones((12, 16, 3))

        def interrupted():
            yield rgb, [rgb]
            raise OSError("synthetic interruption")

        for invalid in [[], [(rgb, [])], [(rgb, [rgb[:4]])]]:
            with self.assertRaises(ValueError):
                write_sheet(self.page, ["sample"], invalid)
            self.assertFalse(self.page.exists())
        with self.assertRaises(OSError):
            write_sheet(self.page, ["sample"], interrupted())
        self.assertFalse(self.page.exists())

    def test_standalone_privacy_and_three_ordered_previews(self):
        write_report(self.page, _summary(), [_example()])
        html = self.page.read_text(encoding="utf-8")
        self.assertEqual(self.page.stat().st_mode & 0o077, 0)
        for token in ("hidden", "<script", "http:", "https:", "file:", str(self.page),
                      "Affine + tone curves", "Synthetic reference", "Pixelwise LUT"):
            self.assertNotIn(token, html)
        self.assertNotRegex(html, r'href="(?!#)')
        for text in ("default-src 'none'", "img-src data:", "width=device-width",
                     "sample-look", "ΔE2000", "20 pairs", "8 groups", "2 excluded",
                     "37.5% median coverage", "6.50", "3.50", "2.30", "5.87", "Group 7",
                     "Offline approximation", "flat, unclipped areas", "PRIVATE",
                     "Decoded input", "Held-out prediction", "Camera reference"):
            self.assertIn(text, html)
        images = re.findall(r'src="data:image/jpeg;base64,([^"]+)"', html)
        self.assertEqual(len(images), 3)
        for payload, expected in zip(images, np.eye(3)):
            with Image.open(BytesIO(b64decode(payload, validate=True))) as image:
                self.assertEqual(image.format, "JPEG")
                self.assertEqual(image.size, (347, 520))
                self.assertFalse(image.getexif())
                assert_allclose(np.asarray(image)[0, 0], expected * 255, atol=2)

    def test_frozen_check_separates_flat_and_all_block_scores(self):
        stats = dict(metric="CIEDE2000", pairs=2, excluded=1, coverage=.245,
                     base=4.55, lut=2.33, p95=4.21, all_blocks=2.67, p90_blocks=6.2)
        write_check(self.page, {"looks": {"sample-look": stats}}, [_example(), _example()])
        html = self.page.read_text(encoding="utf-8")
        for text in ("Frozen LUT check", "no refit", "flat, unclipped areas", "2 pairs",
                     "1 excluded", "24.5% median coverage", "4.55", "2.33", "4.21",
                     "All-block stress check", "photo median 2.67", "photo 90th percentile 6.20",
                     "Pair 2 of 2", "Decoded input", "Frozen LUT prediction", "Camera reference"):
            self.assertIn(text, html)
        self.assertEqual(html.count("data:image/jpeg;base64,"), 6)
        self.assertNotRegex(html, "Group | groups|Affine|Held-out|independent")

    def test_frozen_check_does_not_publish_extra_fields_or_identifiers(self):
        slug, _, *images = _example()
        summary = _summary()
        summary["looks"][slug].update(all_blocks=1.23, p90_blocks=4.56)
        write_check(self.page, summary, [(slug, "hidden-identifier", *images)])
        html = self.page.read_text(encoding="utf-8")
        self.assertNotRegex(html, "hidden|Affine| groups|<script")
        self.assertEqual(self.page.stat().st_mode & 0o077, 0)

    def test_synthetic_curve_scores_and_in_page_navigation(self):
        summary = _summary()
        summary["synthetic"] = True
        looks = summary["looks"]
        looks["sample-look"]["curves"] = 2.75
        looks["other-look"] = dict(looks["sample-look"])
        looks["sample-look"].update(all_blocks=3.01, p90_blocks=5.37)
        looks["other-look"]["all_blocks"] = 2.85
        rgb = np.full((6, 9, 3), .5)
        examples = [("sample-look", n, rgb, rgb, rgb) for n in range(1, 31)]
        examples.append(("other-look", 1, rgb, rgb, rgb))
        write_report(self.page, summary, examples)
        html = self.page.read_text(encoding="utf-8")
        self.assertIn("SYNTHETIC", html)
        self.assertNotIn("Camera reference", html)
        self.assertNotIn("CONTAINS PHOTOS", html)
        self.assertEqual(html.count('alt="Synthetic reference"'), 31)
        self.assertIn("Group 30 · 30 of 30", html)
        self.assertIn("Group 1 · 1 of 1", html)
        self.assertIn("Affine + tone curves</dt><dd>2.75", html)
        self.assertIn("including edges and clipping", html)
        self.assertIn("photo median 3.01 · photo 90th percentile 5.37", html)
        self.assertIn("photo median 2.85</p>", html)
        self.assertLess(html.index(">Affine<"), html.index(">Affine + tone curves<"))
        self.assertLess(html.index(">Affine + tone curves<"), html.index(">LUT<"))
        self.assertIn('<a href="#look-2">other-look</a>', html)
        anchors = set(re.findall(r'id="([^"]+)"', html))
        self.assertEqual(set(re.findall(r'href="([^"]+)"', html)), {"#" + key for key in anchors})

    def test_summary_without_examples_and_no_overwrite(self):
        summary = _summary()
        summary["looks"]["sample-look"]["metric"] = "|ΔL*|"
        write_report(self.page, summary, [])
        html = self.page.read_text(encoding="utf-8")
        self.assertIn("|ΔL*|", html)
        self.assertNotIn("<img", html)
        with self.assertRaises(FileExistsError):
            write_report(self.page, _summary(), [_example()])
        self.assertEqual(self.page.read_text(encoding="utf-8"), html)

    def test_high_entropy_triplet_and_mixed_orientations(self):
        noisy = np.random.default_rng(1).random((520, 780, 3), dtype=np.float32)
        examples = [("sample-look", group, rgb, rgb, rgb)
                    for group, rgb in enumerate((noisy, noisy.transpose(1, 0, 2)))]
        write_report(self.page, _summary(), examples)
        html = self.page.read_text(encoding="utf-8")
        self.assertEqual(html.count('width="520" height="347"'), 3)
        self.assertEqual(html.count('width="347" height="520"'), 3)

    def test_untrusted_labels_and_invalid_scores_leave_no_report(self):
        for key, value in [("metric", "<script>"), ("metric", "/path"),
                           ("coverage", 1.1), ("lut", np.nan), ("pairs", "private")]:
            summary = _summary()
            summary["looks"]["sample-look"][key] = value
            with self.assertRaises(ValueError):
                write_report(self.page, summary, [])
            self.assertFalse(self.page.exists())
        with self.assertRaises(ValueError):
            write_report(self.page, {"looks": {"../raw.raf": _summary()["looks"]["sample-look"]}}, [])
        self.assertFalse(self.page.exists())

    def test_bad_last_image_cleans_up_previous_previews(self):
        slug, group, a, b, c = _example()
        for invalid in [c[:50], c.astype(np.uint8), c * 2, np.full(c.shape, np.nan)]:
            with self.assertRaises(ValueError):
                write_report(self.page, _summary(), [(slug, group, a, b, invalid)])
            self.assertFalse(self.page.exists())
