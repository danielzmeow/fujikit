# Offline X-T50 recipe compatibility check

The FujiKit starter returned **136 integer mappings** across 14 properties. Every emitted integer agreed with the pinned Shutterline decoder. There were **five deliberate refusals** where the Shutterline decoder returns an integer. For the remaining **917,363 cases**, neither codec emitted a profile integer. Most of those cases are unrecognized or out-of-range words.

## Reproduce

Use a trusted starter AAR, Git, unzip, JDK 17 and the Kotlin JVM compiler on macOS or Linux. The reference run used Corretto 17.0.21 and kotlinc 2.5.0. Supply a local checkout containing [Shutterline revision e2466e1](https://github.com/ReVaas/shutterline/tree/e2466e1569063b1560df92e25168b5ee5c419a55). Neither the checkout nor the archive is modified.

```sh
bash check.sh /path/to/fuji-usb-android-0.1.0.aar /path/to/shutterline
```

The script reads [Settings.kt](https://github.com/ReVaas/shutterline/blob/e2466e1569063b1560df92e25168b5ee5c419a55/app/src/main/java/dev/revaas/shutterline/profiles/Settings.kt) and [CameraCodec.kt](https://github.com/ReVaas/shutterline/blob/e2466e1569063b1560df92e25168b5ee5c419a55/app/src/main/java/dev/revaas/shutterline/ptp/CameraCodec.kt) from pinned Git objects and checks their blob identities. It extracts classes.jar from the supplied AAR into a temporary directory and compiles the two source files with Parity.kt. It needs no Android device, Gradle build, network or camera.

## Method

For each of 14 properties, vary that property through all 65,536 unsigned words while holding the other 13 at the synthetic baseline in Parity.kt. Check the raw word, property ID and profile key. Compare the starter's field projection with CameraCodec.fromCamera. For shared integer mappings, also verify the projected map. For the five exceptions, require a whole-profile refusal and retention of the raw word. Fail on any unexpected discrepancy or missing exception.

| Property | Key | Matching integer mappings |
| --- | --- | ---: |
| D001 | filmSimulation | 20 |
| 5005 | whiteBalance | 10 |
| D007 | dynamicRange | 3 |
| D023 | grain | 7 |
| D029 | colorChrome | 3 |
| D030 | colorChromeFxBlue | 3 |
| D320 | highlightTone | 7 |
| D321 | shadowTone | 7 |
| D008 | color | 9 |
| 5015 | sharpness | 9 |
| D032 | clarity | 11 |
| D01C | highIsoNr | 9 |
| D00B | wbShiftRed | 19 |
| D00C | wbShiftBlue | 19 |

## Review-only exceptions

- **5005 = 8007** identifies Kelvin mode. The snapshot does not include a color temperature.
- **5005 = 8008, 8009 or 800A** identifies a custom white balance whose reference data is absent.
- **D007 = FFFF** can indicate Auto or control by D-Range Priority. The snapshot cannot distinguish them.

Both decoders decline to project half-step tones as whole integers. The starter retains the signed half-step for display. Multiple grain-off words share one profile integer and retain distinct raw words.

This is a synthetic single-property comparison. It does not exercise combinations exhaustively, certify USB transport or camera behavior, establish which custom slot is active, verify saved profiles or run the app. The reference run used the Java 8 classes from the 0.1.0 preview AAR. Rerun the check when either side changes.
