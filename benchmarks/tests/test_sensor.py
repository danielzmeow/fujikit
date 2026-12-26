from contextlib import redirect_stdout
from hashlib import sha256
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

from fujibench import roundtrip, sensor
from fujibench.__main__ import main


class SensorTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.source = self.root / "untrusted.raf"
        self.source.write_bytes(b"ORIGINAL")

    def test_strict_pin_no_file_extension_or_size_shortcuts(self):
        with self.assertRaisesRegex(ValueError, "7300"):
            sensor.run(self.source, self.root / "bad")
        self.assertFalse((self.root / "bad").exists())
        with patch.object(sensor, "FILE_SIZE", 8):
            with self.assertRaisesRegex(ValueError, "checksum"):
                sensor._source(self.source)
            with patch.object(sensor, "DONOR_SHA256", sha256(b"ORIGINAL").hexdigest()):
                self.assertEqual(sensor._source(self.source), b"ORIGINAL")
                alias = self.root / "alias"
                alias.symlink_to(self.source)
                with self.assertRaises(ValueError):
                    sensor._source(alias)

    def test_reject_misaligned_or_out_of_range_writes(self):
        a = np.zeros((18, 18), dtype=np.uint16)
        for box, codes in (([0,0,17,12], [1050]*3), ([0,0,24,12], [1050]*3),
                           ([0,0,12,12], [1050, 1022, 1050]), ([0,0,12,12], [16384]*3)):
            with self.assertRaises(ValueError):
                sensor._paint(a, box, codes)
        self.assertFalse(a.any())

    def test_container_margins_and_cfa_phase(self):
        plane = np.full((18, 24), 131, dtype="<u2")
        data = b"prefix" + plane.tobytes()
        page = dict(background=[1023]*3, patches=[dict(patch=[6,6,18,12],
                                                      codes=[1100, 1200, 1300])])
        with patch.multiple(sensor, OFFSET=6, FILE_SIZE=len(data), SHAPE=plane.shape,
                            VISIBLE=(0,6,18,18), CANVAS=(0,6,18,18)):
            out = sensor._plane(data, page)
            self.assertTrue((out[:6] == 131).all())
            self.assertTrue((out[:,18:] == 131).all())
            self.assertTrue((out[12:,:18] == 1023).all())
            self.assertEqual(out[6,6:12].tolist(), [1200,1200,1100,1200,1200,1300])
            self.assertEqual(out[11,6:12].tolist(), [1100,1300,1200,1300,1100,1200])
            self.assertTrue((plane == 131).all())
            dest = self.root / "copy.raf.fixture"
            result = sensor._write_copy(dest, data, out)
            self.assertEqual(dest.read_bytes(), b"prefix" + out.tobytes())
            self.assertEqual(result, sha256(dest.read_bytes()).hexdigest())
            self.assertEqual(dest.stat().st_mode & 0o077, 0)
            with self.assertRaises(FileExistsError):
                sensor._write_copy(dest, data, out)

    def test_disjoint_training_and_holdout_after_sensor_quantization(self):
        sets = {}
        pages = sensor.layouts()
        self.assertEqual(len(pages), 7)
        self.assertEqual(sum(len(p["patches"]) for p in pages), 2866)
        self.assertEqual(sensor._project([0,0,2160,1440]), list(sensor.CANVAS))
        for page in pages:
            for box, sample, codes in roundtrip._layout(page["patches"], sensor.SHAPE):
                self.assertTrue(all(c % 6 == 0 for c in box + sample))
                self.assertTrue(all(1023 <= c <= 16383 for c in codes))
            if page.get("split"):
                sets[page["id"]] = {tuple(p["codes"]) for p in page["patches"]
                                    if p["role"] == page["split"]}
        self.assertEqual(sets["train-a"], sets["train-b"])
        self.assertEqual(sets["holdout-a"], sets["holdout-b"])
        self.assertEqual(len(sets["train-a"]), 729)
        self.assertEqual(len(sets["holdout-a"]), 512)
        self.assertTrue(sets["train-a"].isdisjoint(sets["holdout-a"]))

    def test_linear_wb_compensation_stays_below_sensor_white(self):
        self.assertEqual(sensor.codes([0]*3), [1023]*3)
        white = sensor.codes([1]*3)
        self.assertLess(white[0], white[2])
        self.assertLess(white[2], white[1])
        recovered = (np.array(white)-1023)*np.array([682,302,448])/302/15360
        np.testing.assert_allclose(recovered, [.9]*3, atol=1e-4)
        for data in ([-1,0,0], [0,1,2], [0,float("nan"),.5], [0,1]):
            with self.assertRaises(ValueError):
                sensor.codes(data)

    def test_no_completed_receipt_or_temporary_container_after_failed_check(self):
        dest = self.root / "bad"
        def failure(source, page, folder):
            (folder / "synthetic.raf.fixture").write_bytes(b"partial")
            raise ValueError("failed")
        with patch.object(sensor, "_source", return_value=b"test"), \
                patch.object(sensor, "_exercise", side_effect=failure):
            with self.assertRaisesRegex(ValueError, "failed"):
                sensor.run(self.source, dest)
            self.assertFalse(list(dest.iterdir()))
            with self.assertRaises(FileExistsError):
                sensor.run(self.source, dest)

    def test_cli_produces_private_reports_retention_is_explicit(self):
        def exercise(source, page, folder):
            (folder / (page["id"] + ".raf.fixture")).write_bytes(b"fake")
            stats = dict(id=page["id"], patches=1, pixels=36, sample_pixels=36, max_abs_error=0.)
            entry = dict(layout=dict(patches=[dict(id="p", sample_id="a", codes=[1000]*3)]),
                         centers=[dict(id="p", measured=[1., .5, .1])])
            return stats, entry, np.zeros((10, 10, 3))
        with patch.object(sensor, "_source", return_value=b"fake"), \
                patch.object(sensor, "_exercise", side_effect=exercise):
            for keep in (False, True):
                dest = self.root / str(keep)
                extra = ["--keep-fixtures"] if keep else []
                with redirect_stdout(StringIO()) as text:
                    main(["sensor", "--donor", str(self.source), "--out", str(dest), *extra])
                self.assertNotIn(str(self.source), text.getvalue())
                files = list(dest.glob("*.fixture"))
                self.assertEqual(len(files), 7 if keep else 0)
                self.assertFalse(list(dest.glob("*.raf")))
                self.assertEqual(dest.stat().st_mode & 0o077, 0)
                stats = json.loads((dest / "summary.json").read_text())
                self.assertTrue(stats["synthetic"])
                self.assertFalse(stats["camera_tested"])
                self.assertEqual(stats["retained"], keep)
                self.assertEqual((dest / "readback.html").read_text().count("data:image/jpeg;"), 7)
