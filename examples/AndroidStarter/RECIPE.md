# Read an X-T50 base recipe

[Shutterline’s USB notes](https://github.com/ReVaas/shutterline/blob/e2466e1569063b1560df92e25168b5ee5c419a55/docs/PROTOCOL.md) describe a camera in USB RAW CONV./BACKUP RESTORE mode. On the reported X-T50 running firmware 1.32, treat the main settings as a manual base reading, even if the photographer has selected C1. The block from D18C through D1A5 changed between reads even though D18C stayed at 1. **Label this reading “Base / manual settings”.** There is no active-slot result.

[BaseRecipe.java](src/main/java/dev/fujikit/recipe/BaseRecipe.java) is pure Java 8. It does no I/O. The [USB reader](src/main/java/dev/fujikit/usb/RecipeReader.java) verifies the connection mode and returns unsigned words. Use one complete snapshot at a time. Combining partial reads can accidentally assemble a recipe the camera never held.

## Inspect before saving

In Kotlin, accept a snapshot from the reader and return the exact fields for review.

```kotlin
import dev.fujikit.recipe.BaseRecipe
import dev.fujikit.usb.RecipeReader

fun inspectBase(snapshot: RecipeReader.Snapshot): BaseRecipe {
    require(snapshot.unavailable.isEmpty()) { "Incomplete base reading" }
    return BaseRecipe.decode(snapshot.model, snapshot.firmware, snapshot.words)
}
```

1. Display `reading.fields()` with each field's `key`, `value`, `evidence` and `mayBeInactive`. For a null value show the unsigned `word` as an unknown reading. Never fill in a default.
2. Keep the complete snapshot for review. `reading.isFullyDecoded()` means the base words have labels. It does not guarantee an integer profile is possible. For example, a tone of −0.5 has a label and no integer equivalent.
3. After the user reviews the values, call `reading.profileValues()` for a read-only map of 14 Shutterline setting IDs to integers. Preserve the raw fields separately if you need dormant values or alias distinctions. The map contains no ISO, shutter speed, aperture or exposure compensation. [Shutterline's profile model](https://github.com/ReVaas/shutterline/blob/e2466e1569063b1560df92e25168b5ee5c419a55/app/src/main/java/dev/revaas/shutterline/profiles/Profile.kt) supplies defaults for absent settings, so display only captured keys as measurements.

Invalid model or firmware, missing base words, conflicting mode or malformed unsigned input raise `IllegalArgumentException`. A well-formed but unrecognized word remains visible with `UNKNOWN` evidence. `profileValues()` raises `IllegalStateException` on an unknown word, unrepresentable tone or missing white-balance context. No partial map is returned. The decoder has no save or camera-write operation.

## Evidence and field mapping

The [X-T50 measurements](https://github.com/ReVaas/shutterline/blob/e2466e1569063b1560df92e25168b5ee5c419a55/docs/PROTOCOL.md#recipe-settings-over-usb-x-t50-firmware-132-read-2026-12-26) are a community report from Windows. `MENU_MATCHED` marks examples in that report. `DOCUMENTED` covers other recognized values from the [profile definitions](https://github.com/ReVaas/shutterline/blob/e2466e1569063b1560df92e25168b5ee5c419a55/app/src/main/java/dev/revaas/shutterline/profiles/Settings.kt), [codec](https://github.com/ReVaas/shutterline/blob/e2466e1569063b1560df92e25168b5ee5c419a55/app/src/main/java/dev/revaas/shutterline/ptp/CameraCodec.kt) and FujiKit's [live property catalog](https://github.com/maam00/fujikit/blob/v0.9.0/Sources/FujiKit/LiveProps.swift). Neither label qualifies an Android connection. White-balance shifts remain unverified, so every complete reading currently reports `hasUnverifiedValues()`.

| Property (hex) | Profile key | Menu-matched examples | Limits |
| --- | --- | --- | --- |
| D001 | filmSimulation | 2, 11, 12 | Color-dependent fields may be dormant with a monochrome or unknown simulation. |
| 5005 | whiteBalance | 2, 4 | Kelvin temperature and custom reference data are outside this read. |
| D007 | dynamicRange | 200, 400 | FFFF may indicate Auto or D-Range Priority. Its owner is unknown. |
| D023 | grain | 6, 4 | Words 1, 6 and 7 all project to Off. The raw word distinguishes them. |
| D029, D030 | colorChrome, colorChromeFxBlue | 1, 3 | Profile values are 0, 1 and 2. |
| D320, D321 | highlightTone, shadowTone | −10, 10 signed | Divide by ten. Half steps remain exact text. |
| D008, 5015, D032 | color, sharpness, clarity | 20 | Signed tenths, whole menu steps only. |
| D01C | highIsoNr | 2000 hex, 4000 hex | Nonlinear table. The mapping from 7000 hex to −3 still needs hardware confirmation. |
| D00B, D00C | wbShiftRed, wbShiftBlue | None | Signed −9 through 9, without scaling. |

For offline diagnostics only, `observations()` retains additional one-word properties in the input. `isSelectorDependent(id)` identifies the ambiguous D18C–D1A5 range. The USB reader never requests that block. The input accepts only unsigned words, so never truncate a slot name, string or larger payload to fit. All examples use synthetic data.
