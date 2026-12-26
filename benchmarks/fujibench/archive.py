"""Strict Recipe Archive v2. Only the Python standard library and exchange.py are needed."""
import json
import sys

from .exchange import EFFECT, FIELDS, LIMIT, _load, _object, _require

FORMAT = "fujikit.recipe-archive.v2"
EXTRAS = dict(white_balance=("Auto White Priority", "Underwater"), dynamic_range=("Auto",),
              smooth_skin=EFFECT, d_range_priority=(*EFFECT, "Auto"),
              mono_wc=range(-18, 19), mono_mg=range(-18, 19))


def decode(data: bytes) -> dict:
    """Decode bytes directly so duplicate names and imprecise numbers cannot disappear."""
    try:
        doc = _load(data)
        _require(type(doc) is dict and doc.keys() == {"format", "recipe", "extras"})
        recipe, extras = doc["recipe"], doc["extras"]
        _require(doc["format"] == FORMAT and type(extras) is dict and extras.keys() <= EXTRAS.keys())
        _object(recipe, dict(FIELDS, why=str))
        _object(extras, {key: EXTRAS[key] for key in extras})
        _require(recipe["white_balance"] != "Kelvin" or recipe["kelvin"] != 0)
        _require("white_balance" not in extras or recipe["white_balance"] == "Auto")
        _require("dynamic_range" not in extras or recipe["dynamic_range"] == "DR100")
        return doc
    except (ValueError, UnicodeError, RecursionError, OverflowError):
        raise ValueError("Invalid Recipe Archive v2 document") from None


def encode(doc: dict) -> bytes:
    """Validate edits before export."""
    data = json.dumps(doc, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode("utf-8")
    decode(data)
    return data


def pack(recipe: dict, extras: dict | None = None) -> dict:
    return decode(encode(dict(format=FORMAT, recipe=recipe, extras={} if extras is None else extras)))


def downgrade(doc: dict, *, allow_lossy=False) -> tuple[dict, list[str]]:
    checked = decode(encode(doc))
    dropped = sorted(checked["extras"])
    if dropped and allow_lossy is not True:
        raise ValueError("Would drop " + ", ".join(dropped))
    return checked["recipe"], dropped


if __name__ == "__main__":
    try:
        payload = encode(decode(sys.stdin.buffer.read(LIMIT + 1)))
    except ValueError:
        print("reject")
    else:
        sys.stdout.buffer.write(b"archive\n" + payload)
