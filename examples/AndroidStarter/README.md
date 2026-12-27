# Read Fujifilm base settings on Android

**Developer preview for X-T50 firmware 1.32.** Read 14 settings over USB and show the camera menu values alongside the raw words. The example does not select a custom slot, change a setting, read photos or upload data. The Android path has passed simulations only. A phone and camera test is still needed.

[Download the source and tests](https://github.com/maam00/fujikit/releases/download/android-v0.1.0/AndroidStarter.zip) · [Android library](https://github.com/maam00/fujikit/releases/download/android-v0.1.0/fuji-usb-android-0.1.0.aar) · [SHA-256 checksums](https://github.com/maam00/fujikit/releases/download/android-v0.1.0/SHA256SUMS)

## Try the simulator

Run this command inside AndroidStarter with JDK 17 and Python 3.9+. The simulator runs offline without Gradle, the Android SDK or a phone.

```sh
python3 check.py
```

[Example.java](src/test/java/dev/fujikit/Example.java) reads a simulated Classic Chrome recipe. Look for DR200, a highlight tone of −1 and a red shift of −1. The next read preserves −0.5 on screen and refuses to round it for an integer profile. A third read with a missing setting must fail.

## Add the reader to an app

Use the AAR in an Android **application** module with minSdk 21+ and Java 8 language support. Put the file under the module's `libs` directory and add the dependency in `build.gradle.kts`.

```kotlin
dependencies {
    implementation(files("libs/fuji-usb-android-0.1.0.aar"))
}
```

The AAR includes the reader and decoder with no third-party dependencies. It declares USB host support as optional. The sample activity and test doubles are separate. The host app controls camera selection, [USB permission](https://developer.android.com/develop/connectivity/usb/host) and persistence.

```kotlin
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import dev.fujikit.recipe.BaseRecipe
import dev.fujikit.usb.AndroidRecipeReader

// Call on a worker thread after the user grants access to this camera.
fun inspect(manager: UsbManager, device: UsbDevice): BaseRecipe {
    val snapshot = AndroidRecipeReader.read(manager, device, 5000)
    check(snapshot.unavailable.isEmpty()) { "Missing settings: ${snapshot.unavailable.keys}" }
    return BaseRecipe.decode(snapshot.model, snapshot.firmware, snapshot.words)
}
```

Display `fields()` first. Preserve unknown values, inactive flags and evidence. Use `profileValues()` only after review and handle `IllegalStateException` when the target format cannot represent the reading. A base reading says nothing about the active C1–C7 slot. Unread exposure settings must never appear as measurements.

- [USB transport and failure handling](TRANSPORT.md) covers the fixed commands, exclusive use and timeout.
- [Decoding and evidence](RECIPE.md) explains why Kelvin, custom white balance and ambiguous dynamic range stay out of integer profiles.
- [Reproduce a Kotlin codec comparison](checks/codec/REPORT.md) with a local Shutterline checkout. Varying each of the 14 words independently checked 917,504 inputs. Of these, 136 produced matching integers, 917,363 produced no integer on either side, and five stayed review-only in FujiKit. Combinations and USB behavior require separate checks.

## Build the library and inspector

With Android platform 36 and build-tools 35.0.0 installed, run the following from this directory.

```sh
python3 check.py --android-jar "$ANDROID_HOME/platforms/android-36/android.jar" \
  --build-tools "$ANDROID_HOME/build-tools/35.0.0" --out build --sample-apk
```

This also runs 13 simulated Android USB cases against the compiled library, converts the library to DEX at API 21, and builds an **unsigned** inspector for **API 33+**. Omit `--sample-apk` to keep only the AAR. The APK needs local signing before installation. Alternatively use [InspectActivity.java](sample/InspectActivity.java) in a Java Android app with namespace `dev.fujikit.inspector`, compileSdk 36, minSdk 33, the [sample manifest](sample/AndroidManifest.xml) and the AAR. The activity starts a scan only after a tap. Results stay in memory.

## First hardware check

1. Use a USB host phone, a data cable and one X-T50 running 1.32. Close other camera apps. Choose **USB RAW CONV./BACKUP RESTORE** on the camera. Record the base menu settings before connecting.
2. Tap **Read base settings**. Try denying USB permission first. There should be no read. Try again, grant access and compare the 14 entries against the menu, especially WB shifts and half-step tones. A star means the exact value still needs menu confirmation.
3. Repeat once without changing anything. Verify that another app can acquire the camera after the read. Stop on an identity, mode, timeout or missing-field failure. Do not force a claim or retry a command on the same session.
4. For a reproducible discrepancy record the Android version, camera model, firmware, USB mode, property ID, unsigned word and expected menu value. Keep photos, logs containing device identifiers, serial numbers and USB paths private.

The [original Windows observations](https://github.com/ReVaas/shutterline/blob/e2466e1569063b1560df92e25168b5ee5c419a55/docs/PROTOCOL.md#L225-L246) come from Shutterline. The Android reader is an independent implementation. No Android device or camera was used for the checks reported here.
