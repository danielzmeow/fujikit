"""Synthetic ExifTool responses. No photos, ExifTool installation or camera required."""
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

from fujibench.donor import inspect_folder


class DonorTests(unittest.TestCase):
    def setUp(self):
        self.root = Path("/private-fixture")
        self.original = {
            "File:FileType": "RAF", "IFD0:Make": "FUJIFILM", "IFD0:Model": "X100VI",
            "FujiFilm:ImageGeneration": 0, "RAF:RAFCompression": 0,
        }
        files = patch("fujibench.donor._files")
        run = patch("fujibench.donor.subprocess.run")
        self.addCleanup(files.stop)
        self.addCleanup(run.stop)
        self.files, self.run = files.start(), run.start()

    def simulate(self, rows, status=0):
        records = {str(self.root / f"-private-{i}.RAF"): tags for i, tags in enumerate(rows)}
        self.files.return_value = [Path(name) for name in records]

        def read(cmd, **kwargs):
            batch = [{"SourceFile": arg, **records[arg]} for arg in cmd if arg in records]
            return subprocess.CompletedProcess(cmd, status, json.dumps(batch).encode())

        self.run.side_effect = read
        return inspect_folder(self.root)

    def test_uses_only_numeric_raf_compression_with_no_firmware_requirement(self):
        rows = [{**self.original, "RAF:RAFCompression": code, "IFD1:Compression": 6,
                 "IFD0:Software": "private", "ExifIFD:SerialNumber": "private"}
                for code in (0, 2, 2, 3)]
        self.assertEqual(self.simulate(rows),
                         dict(files=4, uncompressed=1, lossless=2, lossy=1, other=0, unknown=0))
        cmd = self.run.call_args.args[0]
        self.assertEqual(cmd[:3], ["exiftool", "-config", ""])
        self.assertIn("-n", cmd)
        self.assertIn("-RAF:RAFCompression", cmd)
        self.assertIn("-FujiFilm:ImageGeneration", cmd)
        self.assertFalse(any("=" in arg or "Serial" in arg for arg in cmd))
        self.files.assert_called_once_with([self.root], {".raf"})

    def test_excludes_other_models_formats_and_redevelopments(self):
        rows = [{**self.original, tag: value} for tag, value in (
            ("IFD0:Model", "X-T5"), ("IFD0:Make", "other"),
            ("File:FileType", "JPEG"), ("FujiFilm:ImageGeneration", 1))]
        self.assertEqual(self.simulate(rows),
                         dict(files=4, uncompressed=0, lossless=0, lossy=0, other=4, unknown=0))

    def test_missing_unrecognized_or_ambiguous_values_never_default_to_zero(self):
        rows = [{k: v for k, v in self.original.items() if k != drop} for drop in self.original]
        rows.extend({**self.original, tag: value} for tag in
                    ("FujiFilm:ImageGeneration", "RAF:RAFCompression")
                    for value in (None, False, "0", 0.0, 77))
        rows.extend([{**self.original, "RAF:RAFCompression": 1},
                     {**self.original, "ExifTool:Warning": "private"},
                     {"IFD1:Compression": 0}])
        self.assertEqual(self.simulate(rows)["unknown"], len(rows))

    def test_corrupt_file_does_not_hide_successful_records_or_leak_details(self):
        result = self.simulate([self.original, {**self.original, "ExifTool:Error": "private"}], 1)
        self.assertEqual(result, dict(files=2, uncompressed=1, lossless=0, lossy=0, other=0, unknown=1))

    def test_empty_and_multiple_batches(self):
        self.assertEqual(self.simulate([]),
                         dict(files=0, uncompressed=0, lossless=0, lossy=0, other=0, unknown=0))
        self.run.assert_not_called()
        result = self.simulate([self.original] * 65)
        self.assertEqual(self.run.call_count, 2)
        self.assertEqual(result["uncompressed"], 65)

    def test_incomplete_or_invalid_output_and_tool_failures_are_private(self):
        self.files.return_value = [self.root / "private.RAF"]
        for data in (b"private", b"[]", b'[{"SourceFile": "wrong-private-file"}]'):
            self.run.return_value = subprocess.CompletedProcess([], 0, data)
            with self.assertRaises(RuntimeError) as exc:
                inspect_folder(self.root)
            self.assertNotIn("private", str(exc.exception))
        for error in (FileNotFoundError("private"), OSError("private"),
                      subprocess.TimeoutExpired(["exiftool", "private"], 120)):
            self.run.side_effect = error
            with self.assertRaises(RuntimeError) as exc:
                inspect_folder(self.root)
            self.assertNotIn("private", str(exc.exception))
            self.assertTrue(exc.exception.__suppress_context__)
        with self.assertRaises(RuntimeError):
            self.simulate([self.original], 1)


if __name__ == "__main__":
    unittest.main()
