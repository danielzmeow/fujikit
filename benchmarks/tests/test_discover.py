"""Synthetic metadata only. No camera, user files or ExifTool installation required."""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import traceback
import unittest
from unittest.mock import patch

from fujibench.discover import _metadata, camera_info, discover, verify


class DiscoverTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.tags = {}
        self.exif = {
            "IFD0:Make": "FUJIFILM", "IFD0:Model": "X100VI",
            "IFD0:Software": "Digital Camera X100VI Ver9.99",
            "IFD0:Orientation": "Horizontal (normal)",
            "ExifIFD:DateTimeOriginal": "2000:01:02 03:04:05",
            "ExifIFD:SubSecTimeOriginal": "42", "ExifIFD:SerialNumber": "fixture-private",
            "FujiFilm:ImageCount": 5, "ExifIFD:ExposureTime": "1/250",
            "ExifIFD:FNumber": 4, "ExifIFD:ISO": 200,
        }
        self.add("negative.RAF", {
            "File:FileType": "RAF", "FujiFilm:ImageGeneration": "Original Image",
            "RAF:RawImageFullSize": "7872x5196",
        })
        self.add("different-name.jpg", {
            "File:FileType": "JPEG", "FujiFilm:ImageGeneration": "Re-developed from RAW",
            "File:ImageWidth": 7728, "File:ImageHeight": 5152,
            "ExifIFD:ExifImageWidth": 7728, "ExifIFD:ExifImageHeight": 5152,
            "FujiFilm:WhiteBalance": "Auto", "FujiFilm:FilmMode": "Classic Chrome",
            "FujiFilm:HighlightTone": 1, "FujiFilm:ShadowTone": -1,
        })

    def add(self, name, metadata, data=None):
        path = self.root / name
        path.write_bytes(name.encode() if data is None else data)
        self.tags[path] = {**self.exif, **metadata}
        return self.tags[path]

    @property
    def target(self):
        return self.tags[self.root / "different-name.jpg"]

    def simulate_metadata(self):
        def metadata(paths):
            return [(path, self.tags[path]) for path in paths]
        return patch("fujibench.discover._metadata", side_effect=metadata)

    def inventory(self):
        with self.simulate_metadata():
            return discover(self.root, [self.root, self.root])

    def test_monochrome_saturation_without_film_mode(self):
        mono = self.add("plain.JPEG", self.target)
        del mono["FujiFilm:FilmMode"]
        mono["FujiFilm:Saturation"] = "None (B&W)"
        rows = [r for r in self.inventory()["pairs"] if r["mono"]]
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["settings"]["Saturation"], "None (B&W)")

    def test_distinct_looks_share_one_capture_without_private_metadata(self):
        mono = self.add("mono.JPEG", self.target)
        del mono["FujiFilm:FilmMode"]
        mono["FujiFilm:Saturation"] = "Acros Red Filter"
        mono["ExifIFD:LensSerialNumber"] = "fixture-private"
        result = self.inventory()
        self.assertEqual(result["counts"]["captures"], 1)
        self.assertEqual(result["counts"]["jpeg_files"], 2)
        self.assertEqual({p["look"] for p in result["pairs"]}, {"acros-red-filter", "classic-chrome"})
        digest = hashlib.sha256(b"negative.RAF").hexdigest()
        self.assertEqual({p["capture"] for p in result["pairs"]}, {digest})
        for pair in result["pairs"]:
            self.assertEqual(pair["group"], digest)
            self.assertIs(pair["mono"], pair["look"] == "acros-red-filter")
            self.assertEqual(pair["model"], "X100VI")
            self.assertEqual(pair["firmware"], "9.99")
            self.assertEqual(pair["zoom"], 1.0)
            self.assertTrue(Path(pair["target"]).is_absolute())
            self.assertEqual(pair["target_sha256"], hashlib.sha256(Path(pair["target"]).read_bytes()).hexdigest())
            self.assertEqual(pair["raw"], str(self.root / "negative.RAF"))
        self.assertNotIn("fixture-private", json.dumps(result))
        self.assertNotIn(self.exif["ExifIFD:DateTimeOriginal"], json.dumps(result))

    def test_grouping_is_transitive_across_looks_and_includes_exactly_sixty_seconds(self):
        # The original is at 03:04:05.42. The last gap exceeds sixty seconds by 0.01 s.
        raw = self.tags[self.root / "negative.RAF"]
        for number, minute, fraction in [(1, 5, "42"), (2, 6, "42"), (3, 7, "43")]:
            fields = {"ExifIFD:DateTimeOriginal": f"2000:01:02 03:{minute:02d}:05",
                      "ExifIFD:SubSecTimeOriginal": fraction, "FujiFilm:ImageCount": 5 + number}
            self.add(f"frame{number}.raf", {**raw, **fields})
            jpeg = self.add(f"result{number}.jpg", {**self.target, **fields})
            if number == 1:
                jpeg["FujiFilm:FilmMode"] = "Monochrome"
        report = self.inventory()
        self.assertEqual(report["counts"]["groups"], 2)
        self.assertEqual(report["counts"]["captures"], 4)
        rows = {Path(p["raw"]).stem: p for p in report["pairs"]}
        cluster = [rows[k] for k in ("negative", "frame1", "frame2")]
        expected = min(row["capture"] for row in cluster)
        self.assertTrue(all(row["group"] == expected for row in cluster))
        self.assertIs(rows["frame1"]["mono"], True)
        self.assertNotEqual(rows["frame3"]["group"], expected)
        with self.simulate_metadata():
            verify(list(reversed(report["pairs"])))
            rows["frame1"]["group"] = rows["frame3"]["group"]
            with self.assertRaises(ValueError):
                verify(report["pairs"])

    def test_zoom_reads_both_axes_and_only_applies_when_active(self):
        path = self.root / "negative.RAF"
        tags = self.tags[path]
        tags.update({"RAF:RawImageCroppedSize": "7728x5152", "RAF:RawZoomSize": "3888x2592",
                     "RAF:RawZoomActive": "No"})
        with self.simulate_metadata():
            self.assertEqual(camera_info(path), ("X100VI", "9.99", 1.0))
            tags["RAF:RawZoomActive"] = "Yes"
            for size, width in (("3888x2592", 3888), ("5472x3648", 5472)):
                tags["RAF:RawZoomSize"] = size
                self.assertEqual(camera_info(path)[2], 7728 / width)
                self.assertEqual(self.inventory()["pairs"][0]["zoom"], 7728 / width)
            for invalid in ("", "0x0", "100x200", "15456x10304"):
                tags["RAF:RawZoomSize"] = invalid
                with self.assertRaises(ValueError):
                    camera_info(path)
                self.assertFalse(self.inventory()["pairs"])

    def test_verify_rebuilds_each_value_and_rejects_untrusted_paths(self):
        row, = self.inventory()["pairs"]
        alias = self.root / "link.jpg"
        alias.symlink_to(Path(row["target"]))
        changes = [
            ("group", "unrelated"), ("capture", "0" * 64), ("model", "different"),
            ("target_sha256", "1" * 64), ("settings", {}), ("mono", True), ("mono", 0),
            ("look", "invented"), ("firmware", "1.00"), ("zoom", 2.0),
            ("raw", "relative.raf"), ("target", str(alias)), ("target", str(self.root / "absent.jpg")),
        ]
        with self.simulate_metadata():
            verify([row])
            for key, value in changes:
                with self.subTest(key=key), self.assertRaises(ValueError):
                    verify([{**row, key: value}])
            with self.assertRaises(ValueError):
                verify([])
            with self.assertRaises(ValueError):
                verify([row, row])

    def test_verify_rehashes_even_if_metadata_is_unchanged(self):
        row, = self.inventory()["pairs"]
        with self.simulate_metadata():
            for kind in ("raw", "target"):
                path = Path(row[kind])
                before = path.read_bytes()
                path.write_bytes(b"X" * len(before))
                with self.subTest(kind=kind), self.assertRaises(ValueError):
                    verify([row])
                path.write_bytes(before)
            self.target["FujiFilm:ImageGeneration"] = "Original Image"
            with self.assertRaises(ValueError):
                verify([row])

    def test_verify_rejects_duplicate_references_and_conflicting_raw_paths(self):
        self.add("second.jpg", self.target)["FujiFilm:FilmMode"] = "Acros"
        one, two = self.inventory()["pairs"]
        raw = self.root / "negative.RAF"
        self.add("alias.raf", self.tags[raw], raw.read_bytes())
        with self.simulate_metadata():
            verify([one, two])
            for key in ("target", "target_sha256", "look"):
                with self.subTest(key=key), self.assertRaises(ValueError):
                    verify([one, {**two, key: one[key]}])
            with self.assertRaises(ValueError):
                verify([one, {**two, "raw": str(self.root / "alias.raf")}])

    def test_exact_copies_are_counted_only_once(self):
        self.add("copy.jpg", self.target, b"different-name.jpg")
        self.add("copy.raf", self.tags[self.root / "negative.RAF"], b"negative.RAF")
        (self.root / "linked.jpg").symlink_to(self.root / "copy.jpg")
        result = self.inventory()
        self.assertEqual(len(result["pairs"]), 1)
        self.assertEqual(result["counts"]["duplicate_raw"], 1)
        self.assertEqual(result["counts"]["duplicate_jpeg"], 1)

    def test_conflicting_raw_requires_manual_resolution(self):
        self.add("another.raf", self.tags[self.root / "negative.RAF"])
        result = self.inventory()
        self.assertFalse(result["pairs"])
        self.assertEqual(result["counts"]["ambiguous_raw_matches"], 1)

    def test_different_bytes_at_same_settings_are_ambiguous(self):
        self.add("another.jpg", self.target)
        result = self.inventory()
        self.assertFalse(result["pairs"])
        self.assertEqual(result["counts"]["ambiguous_targets"], 2)

    def test_a_setting_change_creates_a_distinct_variant(self):
        self.add("variant.jpg", self.target)["FujiFilm:ShadowTone"] = 2
        result = self.inventory()
        self.assertEqual(result, self.inventory())
        self.assertEqual(result["counts"]["looks"], 2)
        self.assertEqual(result["counts"]["captures"], 1)
        self.assertTrue(all(p["look"].startswith("classic-chrome-") for p in result["pairs"]))

    def test_crops_originals_and_incomplete_or_disagreeing_metadata_are_excluded(self):
        changes = {
            "File:FileType": "PNG", "File:ImageWidth": 3840, "ExifIFD:ExifImageHeight": 2160,
            "FujiFilm:ImageGeneration": "Original Image", "IFD0:Model": "OTHER",
            "IFD0:Software": "Digital Camera X100VI Ver1.00", "FujiFilm:ImageCount": 6,
            "ExifIFD:SubSecTimeOriginal": None, "ExifIFD:SerialNumber": "different",
            "ExifIFD:DateTimeOriginal": "2000:00:00 00:00:00",
            "ExifIFD:ISO": 100, "IFD0:Orientation": "Rotate 90 CW",
            "FujiFilm:FilmMode": "Unknown (123)",
        }
        for field, value in changes.items():
            with self.subTest(field=field):
                original = self.target[field]
                self.target[field] = value
                self.assertFalse(self.inventory()["pairs"])
                self.target[field] = original

    def test_fake_raf_without_sensor_metadata_is_excluded(self):
        del self.tags[self.root / "negative.RAF"]["RAF:RawImageFullSize"]
        self.assertEqual(self.inventory()["counts"]["excluded_raw"], 1)
        self.assertFalse(self.inventory()["pairs"])

    def test_unexpected_metadata_order_fails_closed(self):
        paths = list(self.tags)
        response = json.dumps([{"SourceFile": str(path)} for path in reversed(paths)]).encode()
        with patch("fujibench.discover.subprocess.run",
                   return_value=subprocess.CompletedProcess([], 0, response)):
            with self.assertRaises(ValueError):
                list(_metadata(paths))

    def test_exiftool_failures_never_echo_private_arguments(self):
        paths = list(self.tags)
        failures = [
            (FileNotFoundError(2, "Missing", str(paths[0])), "Install ExifTool"),
            (subprocess.TimeoutExpired(["exiftool", *map(str, paths)], 120), "timed out"),
            (PermissionError(13, "Denied", str(paths[1])), "permissions"),
        ]
        for failure, hint in failures:
            with self.subTest(failure=type(failure).__name__):
                with patch("fujibench.discover.subprocess.run", side_effect=failure):
                    with self.assertRaisesRegex(RuntimeError, hint) as caught:
                        list(_metadata(paths))
                self.assertTrue(caught.exception.__suppress_context__)
                self.assertNotIn(str(self.root), "".join(traceback.format_exception(caught.exception)))

    def test_exiftool_error_output_stays_private(self):
        paths = list(self.tags)
        result = subprocess.CompletedProcess([], 1, b"", str(paths).encode())
        with patch("fujibench.discover.subprocess.run", return_value=result):
            with self.assertRaises(RuntimeError) as caught:
                list(_metadata(paths))
        self.assertNotIn(str(self.root), str(caught.exception))


if __name__ == "__main__":
    unittest.main()
