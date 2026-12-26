from pathlib import Path
import tempfile
import unittest

from fujibench import archive, exchange


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        self.recipe = dict(exchange.NEUTRAL, film_sim="Acros+R", name="private-例", why="", kelvin=0)

    def test_loss_and_missing_fields(self):
        original = archive.pack(self.recipe, {"mono_mg": 0, "smooth_skin": "Off"})
        with self.assertRaises(ValueError):
            archive.downgrade(original)
        recipe, losses = archive.downgrade(original, allow_lossy=True)
        self.assertEqual(losses, ["mono_mg", "smooth_skin"])
        self.assertEqual(recipe, self.recipe)
        self.assertEqual(archive.downgrade(archive.pack(recipe)), (recipe, []))
        with self.assertRaises(ValueError):
            exchange.parse(archive.encode(original))

    def test_plan_never_echoes_personal_text(self):
        doc = archive.pack(self.recipe, {"white_balance": "Underwater", "mono_mg": -18})
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "look.json"
            file.write_bytes(archive.encode(doc))
            plan = exchange.plan(file)
        self.assertEqual(plan["kind"], "archive")
        self.assertEqual(plan["looks"][0]["simulation"], "acros-r")
        self.assertEqual(plan["looks"][0]["settingsOutsideMeasurement"], ["extras.mono_mg", "extras.white_balance"])
        self.assertNotIn("private", str(plan))
