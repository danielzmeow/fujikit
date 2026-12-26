"""Recipe Exchange v1 adapter and honest mapping from recipes to base simulations."""
from decimal import Decimal
import json
from pathlib import Path
import sys

LIMIT = 1 << 20
FILMS = {name: name.lower().replace(" ", "-").replace("+", "-") for name in (
    "Provia", "Velvia", "Astia", "Classic Chrome", "Reala Ace", "Pro Neg Hi", "Pro Neg Std",
    "Classic Neg", "Nostalgic Neg", "Eterna", "Eterna Bleach Bypass", "Acros", "Acros+Ye",
    "Acros+R", "Acros+G", "Monochrome", "Monochrome+Ye", "Monochrome+R", "Monochrome+G",
    "Sepia")}
EFFECT = ("Off", "Weak", "Strong")
TONE = tuple(i / 2 for i in range(-4, 9))
ADJUSTMENT = range(-4, 5)
FIELDS = dict(name=str, film_sim=FILMS,
              grain=("Off", "Weak Small", "Strong Small", "Weak Large", "Strong Large"),
              color_chrome=EFFECT, color_chrome_fx_blue=EFFECT,
              white_balance=("Auto", "Auto Ambience", "Daylight", "Shade", "Fluorescent 1",
                             "Fluorescent 2", "Fluorescent 3", "Incandescent", "Kelvin"),
              kelvin=(0, *range(2500, 10001, 10)), wb_shift_r=range(-9, 10), wb_shift_b=range(-9, 10),
              dynamic_range=("DR100", "DR200", "DR400"), highlight=TONE, shadow=TONE,
              color=ADJUSTMENT, sharpness=ADJUSTMENT, noise_reduction=ADJUSTMENT, clarity=range(-5, 6))
EXPOSURE = dict(aperture=str, shutter=str, iso=str, exp_comp=str, nd=bool)
NEUTRAL = dict(grain="Off", color_chrome="Off", color_chrome_fx_blue="Off",
               white_balance="Auto", wb_shift_r=0, wb_shift_b=0, dynamic_range="DR100",
               highlight=0, shadow=0, color=0, sharpness=-4, noise_reduction=0, clarity=0)


def _require(condition):
    if not condition:
        raise ValueError("Invalid Recipe Exchange v1 document")


def _number(token):
    _require("e" not in token.lower())
    value = Decimal(token)
    # All valid numbers are exact half steps, including integral fields.
    _require(value.is_finite() and -18 <= value <= 10000 and Decimal(float(value)) == value)
    return int(value) if int(value) == value else float(value)


def _unique(pairs):
    obj = dict(pairs)
    _require(len(obj) == len(pairs))
    return obj


def _object(obj, fields):
    _require(type(obj) is dict and obj.keys() == fields.keys())
    for key, rule in fields.items():
        value = obj[key]
        if rule is str or rule is bool:
            _require(type(value) is rule)
            if rule is str:
                value.encode("utf-8")
        elif rule is EXPOSURE:
            _object(value, EXPOSURE)
        else:
            _require(type(value) in (int, float, str) and value in rule)


def _load(data: bytes):
    _require(len(data) <= LIMIT)
    return json.loads(data.decode("utf-8"), object_pairs_hook=_unique,
                      parse_int=_number, parse_float=_number, parse_constant=_number)


def parse(data: bytes):
    """Accept a whole document or fail. Never silently drop an incompatible later look."""
    try:
        value = _load(data)
        day = False
        if type(value) is list:
            kind, looks = "list", value
        elif type(value) is dict and "looks" in value:
            day = "summary" in value
            kind, looks = ("day_plan" if day else "moment_plan"), value["looks"]
            fields = dict(summary=str) if day else dict(scene=str, exposure=EXPOSURE, focus_tip=str, why=str)
            _object({k: v for k, v in value.items() if k != "looks"}, fields)
        else:
            kind, looks = "recipe", [value]
        _require(type(looks) is list and 1 <= len(looks) <= 7)
        for look in looks:
            _require(type(look) is dict)
            fields = dict(FIELDS)
            if day:
                fields.update(when=str, exposure=EXPOSURE, tip=str)
            if "why" in look:
                fields["why"] = str
            _object(look, fields)
            _require(look["white_balance"] != "Kelvin" or look["kelvin"] != 0)
        return kind, value, looks
    except (ValueError, UnicodeError, RecursionError, OverflowError):
        raise ValueError("Invalid Recipe Exchange v1 document") from None


def plan(path: Path):
    """Report deviations from the measurement condition without disclosing user text."""
    with path.open("rb") as stream:
        data = stream.read(LIMIT + 1)
    extras = {}
    try:
        kind, _, looks = parse(data)
    except ValueError:
        from . import archive
        doc = archive.decode(data)
        kind, looks, extras = "archive", [doc["recipe"]], doc["extras"]
    rows = []
    for index, look in enumerate(looks, 1):
        changes = [key for key, neutral in NEUTRAL.items() if look[key] != neutral]
        if look["white_balance"] == "Kelvin":
            changes.append("kelvin")
        changes.extend("extras." + key for key in sorted(extras))
        rows.append(dict(position=index, simulation=FILMS[look["film_sim"]],
                         settingsOutsideMeasurement=changes))
    return dict(format="fujibench.recipe-plan.v1", kind=kind, scope="base-simulations-only", looks=rows)


if __name__ == "__main__":
    try:
        result, obj, _ = parse(sys.stdin.buffer.read(LIMIT + 1))
    except ValueError:
        print("reject")
    else:
        print(result)
        print(json.dumps(obj, ensure_ascii=False, separators=(",", ":")))
