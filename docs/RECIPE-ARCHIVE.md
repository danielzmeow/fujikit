# Recipe Archive v2

Keep an extended Fujifilm look intact across apps. A client that understands v2 can
preserve Auto White Priority, Underwater, DR Auto, Smooth Skin, D-Range Priority
and both monochrome tints. Every accepted v2 document round-trips its settings,
including explicit neutral values and fields hidden by the active simulation.

Use [Recipe Exchange v1](RECIPE-EXCHANGE.md) for existing consumers, lists and
plans. Keep the original backup for exact slot recovery. A portable look contains
neither the raw slot properties nor a record of camera identity. All operations
here run offline. They do not authorize writes or guarantee that a camera, firmware
or rendering path can reproduce a look.

## Try it

From the checkout, inspect the [sample archive](../conformance/recipe-archive-v2/examples/white-priority.json)
and try packing a v1 recipe. The final command demonstrates an intentional refusal.

```sh
sample=conformance/recipe-archive-v2/examples/white-priority.json
fuji recipe-archive check "$sample" --json
fuji recipe-archive pack examples/recipes/street-chrome.json | fuji recipe-archive check -
fuji recipe-archive unpack "$sample"
```

`check` reports the white balance and dynamic range carried by v2 and lists
losses a v1 export would cause. `pack` accepts one flat v1 recipe. It warns and
adds an empty `why` when v1 omitted it. Retain the v1 source if that distinction
matters. `unpack` refuses to discard any explicit extra by default. After reviewing
the list, `fuji recipe-archive unpack "$sample" --allow-loss` returns a v1 look with
the documented fallbacks.

For a local Fujifilm RAF or JPEG, run `fuji recipe-archive from-photo PHOTO`.
The output uses the name `Imported`. No filename, camera serial or capture date
is needed. The command uses the available MakerNote fields. Review reported
defaults or substitutions before supplying `--allow-loss`. A stripped or
unrepresentable source can still fail. Keep the original photo.

For a local slot backup, start with `fuji recipe-archive from-slot backup.json 3`.
This selects C3. Review any warnings before adding `--allow-loss`. A refusal due
to invalid or unsupported values stands even with that flag. Conversion writes
JSON to standard output and diagnostics to standard error. Use a fresh destination
when redirecting output. A shell can truncate an existing file before a command runs.

## Wire contract

The [schema](../conformance/recipe-archive-v2/schema.json) defines one object with
exactly three required keys. The following complete example includes a hidden
monochrome tint under Classic Chrome.

```json
{
  "format": "fujikit.recipe-archive.v2",
  "recipe": {
    "name": "Window Light",
    "film_sim": "Classic Chrome",
    "grain": "Weak Small",
    "color_chrome": "Weak",
    "color_chrome_fx_blue": "Off",
    "white_balance": "Auto",
    "kelvin": 0,
    "wb_shift_r": 1,
    "wb_shift_b": -2,
    "dynamic_range": "DR100",
    "highlight": -0.5,
    "shadow": 1,
    "color": 0,
    "sharpness": -1,
    "noise_reduction": -2,
    "clarity": 0,
    "why": "Keep white priority when sharing the look."
  },
  "extras": {
    "white_balance": "Auto White Priority",
    "dynamic_range": "Auto",
    "smooth_skin": "Off",
    "d_range_priority": "Weak",
    "mono_wc": -4,
    "mono_mg": 0
  }
}
```

`recipe` is one complete v1 recipe, including `kelvin` and a string `why`. The
`extras` object may be empty. Each member is optional and may appear at most
once. Absence means unspecified. An explicit `"Off"` or `0` means a known value.

| Extra | Values | Meaning and v1 export |
| --- | --- | --- |
| `white_balance` | `Auto White Priority`, `Underwater` | Overrides a required `Auto` carrier. Export substitutes Auto. |
| `dynamic_range` | `Auto` | Overrides a required `DR100` carrier. Export substitutes DR100. |
| `smooth_skin` | `Off`, `Weak`, `Strong` | Dropped on export. |
| `d_range_priority` | `Off`, `Weak`, `Strong`, `Auto` | Dropped on export. Active priority can override DR, Highlight and Shadow in camera. |
| `mono_wc` | Integer −18…18 | Warm/cool menu units. Dropped on export. |
| `mono_mg` | Integer −18…18 | Magenta/green menu units. Dropped on export. |

Save dials even when another mode hides them. Preserve the existing color,
WB shifts and chrome settings under monochrome simulations and an inactive
valid Kelvin temperature under other WB modes. When changing a WB or DR mode,
clear or replace the matching override in the same edit. An inconsistent pair
such as Underwater over Daylight is invalid. Re-selecting plain Auto also
requires removing an existing WB override.

Use the v1 lexical rules before validating the parsed object. Accept UTF-8
without a BOM, at most 1,048,576 bytes including whitespace. Reject duplicate
members even when escaped, unknown keys, nulls, trailing commas, exponents
and numbers that require rounding. Use whole numbers except for exact half
steps on Highlight and Shadow. Preserve semantic values and field presence.
Whitespace, object order and equivalent JSON escapes can change.

## Swift

```swift
import Foundation
import FujiKit

let recipe = Recipe(name: "Window Light", filmSim: .classicChrome)
let look = try RecipeArchive(recipe: recipe, extras: .init(
    whiteBalance: .autoWhitePriority, smoothSkin: .off, monoWarmCool: -4
))
let data = try look.encoded()
let copy = try RecipeArchive.decode(data)
print(copy.effectiveWhiteBalance, copy.effectiveDynamicRange)
for note in copy.downgradeLosses {
    print(note.field, note.reason)
}
```

Use `try copy.downgrade()` for a strict v1 conversion. A user who agrees to
the listed changes can choose `try copy.downgrade(allowLossy: true)`. The
read-only `copy.recipe` exposes the carrier for editors. Using it directly as
an export bypasses the loss check. Make a new validated `RecipeArchive` after
editing either component. This avoids separate mutable override state like
the one needed for [Cassini's camera recipe adapter](https://github.com/charlesbeaumont/cassini/blob/main/Sources/Cassini/Model/CameraRecipe.swift).

### Import a slot or an extracted photo

```swift
func portableSlot(_ backup: Data, number: Int) throws -> Data {
    let result = try RecipeArchive.project(backupData: backup, slot: number)
    for note in result.losses { print(note.field, note.kind, note.reason) }
    return try result.requireArchive().encoded()
}

func portablePhoto(_ photo: URL) throws -> Data {
    let source = try ExifReader.extractRecipe(from: photo, name: "Window Light")
    let result = RecipeArchive.project(source)
    for note in result.losses { print(note.field, note.kind, note.reason) }
    return try result.requireArchive().encoded()
}
```

Both conversions return a `Projection`. An empty `losses` list means the
supported settings in that input converted without a reported substitution.
When a valid archive is available alongside losses, `requireArchive()` refuses
by default. Use `requireArchive(allowLossy: true)` only after reviewing them.
A nil `archive` means the conversion failed. Losses are local diagnostics
and do not become part of the portable JSON.

* **Slot backup.** The strict importer checks the full backup JSON, including
  duplicate keys and unknown fields. It requires distinct slot numbers in
  C1…C7 and the requested slot to be present. It interprets settings only
  for that slot. For an existing `SlotSnapshot`, use `RecipeArchive.project(snapshot)`.
  The reader checks original property words before UI defaults can mask unknown
  codes. Missing active fields, malformed bytes and duplicate property IDs refuse
  conversion. Inactive color fields absent under a monochrome simulation produce
  default notices. Missing optional extras stay absent.
* **Camera details.** Image size, image quality, lens modulation, color space
  and the size remembered with grain Off remain in the backup. Each observed
  omission is reported. Auto DR readbacks of 0 and 0xFFFF map to `Auto`. With
  active D-Range Priority, [0xFFFF can also reflect priority](FUJIFILM-PROTOCOL.md).
  It cannot establish which DR setting would return if priority were disabled.
* **Photo extraction.** The converter recovers supported WB and DR modes from
  structured field notes, and tint and priority from `ExtractedRecipe`. It keeps
  Auto when an applied DR200/DR400 or automatic priority strength was also
  recorded, and reports the separate applied value as a loss. Defaults, rounding
  and clamping remain visible. Unmapped settings, incomplete fixed priority
  and stale overrides can prevent conversion. The converter can only recover
  fields the extractor returned. A frame cannot reconstruct a whole slot.
* **Privacy.** The archive includes the recipe name and `why`. Review both
  before sharing. Extraction may derive a name from a filename unless supplied
  explicitly. Keep the source and diagnostics private.

For exact in-memory slot recovery, keep `let local = RecipeSlotArchive(snapshot)`.
Its `projection` is computed from the immutable original. Calling
`local.reconstructed()` returns the original slot number, name, property order
and hex strings, even if projection failed. Persist the existing `SlotBackup`
separately for long-term recovery. No property writes are generated here.

## Check a port

Run the synthetic corpus with Node and the built Swift CLI from the repository root.

```sh
node conformance/recipe-archive-v2/check.mjs --reference
node conformance/recipe-archive-v2/check.mjs -- .build/debug/fuji recipe-archive adapter
```

Each invocation receives one raw JSON input on stdin. A successful adapter emits
`archive`, a newline and the re-encoded document. It emits `reject` on invalid
input. Passing these cases establishes interchange behavior on the tested corpus.
Camera and rendering compatibility require separate evidence.
