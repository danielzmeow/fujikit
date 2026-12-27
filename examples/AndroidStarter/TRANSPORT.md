# Read base settings over an authorized USB connection

[Shutterline’s protocol notes](https://github.com/ReVaas/shutterline/blob/e2466e1569063b1560df92e25168b5ee5c419a55/docs/PROTOCOL.md#L225-L246) describe X-T50 base settings on firmware 1.32 observed from Windows. The example uses those 14 property IDs. Its USB framing and ownership tests use a simulator. The Android adapter still needs an actual phone and camera check.

## Android integration

Use Android API 21+ with Java 8 language support. Include the Java files under both `src/main/java` and `src/android/java` in the app’s main source set. Keep `src/test/java` for tests. Follow [Android’s USB host guide](https://developer.android.com/develop/connectivity/usb/host) for the manifest, caller-driven device selection and USB permission.

1. Have the user select **USB RAW CONV./BACKUP RESTORE** on the camera and grant this app access. Do not pass the camera to two features at once. Release any existing owner first.
2. On a worker thread, call the blocking adapter once. Pass the selected device and the system USB manager. The adapter never enumerates devices, requests permission or opens a background service.
3. Review the result with the [base decoder](RECIPE.md). Show missing fields and stop before saving an incomplete profile. Keep one snapshot intact. Never combine data from separate reads.

```java
import android.hardware.usb.UsbDevice;
import android.hardware.usb.UsbManager;
import dev.fujikit.recipe.BaseRecipe;
import dev.fujikit.usb.AndroidRecipeReader;
import dev.fujikit.usb.RecipeReader;
import java.io.IOException;

final class InspectCamera {
    static BaseRecipe readOnWorker(UsbManager manager, UsbDevice selected) throws IOException {
        RecipeReader.Snapshot sample = AndroidRecipeReader.read(manager, selected, 5000);
        if (!sample.unavailable.isEmpty()) {
            throw new IOException("Incomplete base settings.");
        }
        return BaseRecipe.decode(sample.model, sample.firmware, sample.words);
    }
}
```

[AndroidRecipeReader](src/android/java/dev/fujikit/usb/AndroidRecipeReader.java) requires vendor `04CB`, interface 0 at alternate setting 0, class/subclass/protocol `06/01/01` and exactly one bulk endpoint in each direction. It opens its own connection, [claims without forcing another driver off](https://developer.android.com/reference/android/hardware/usb/UsbDeviceConnection#claimInterface(android.hardware.usb.UsbInterface,%20boolean)), releases the claim and closes the connection. An unavailable interface, unexpected descriptors or a permission failure stops the scan. The descriptor assumptions still need verification on hardware.

## On the wire

[RecipeReader](src/main/java/dev/fujikit/usb/RecipeReader.java) uses the following fixed [PTP sequence](https://github.com/maam00/fujikit/blob/v0.9.0/docs/FUJIFILM-PROTOCOL.md#21-device-and-session). USB OUT carries only command headers and their parameters. No data-out phase, property write, slot select, shutter, conversion, download or delete is exposed.

| Step | Operation | Gate |
| --- | --- | --- |
| 1 | `OpenSession(1)` · `1002` · transaction 0 | Require success. `201E` means someone else may own the session. Never close or retry it. |
| 2 | `GetDeviceInfo` · `1001` | Match Fujifilm, X-T50, 1.32 and property-read support. Discard the serial number. |
| 3 | `GetDevicePropValue` · `1015` · `D16E` | Require the two-byte mode value 6. |
| 4 | `GetDevicePropValue` on advertised base settings | Read each allowed property once. No `D18C` through `D1A5`, even if advertised. |
| 5 | `CloseSession` · `1003` | Close only our acknowledged session on a synchronized connection. |

The reader accepts only the exact model strings `X-T50` and `FUJIFILM X-T50` and firmware strings `1.32` and `Ver1.32`. It returns `X-T50` and `1.32` to the decoder. A missing or empty final serial field is allowed. A truncated string or bytes after the final field fail the scan.

`words` contains unsigned 16-bit values. For a missing field, `unavailable` records `0` when unadvertised and `0x200A` when the body answered DevicePropNotSupported. A scan with no values fails. Other PTP errors stop the scan. `RecipeReader.Rejected` carries numeric operation and response codes. The returned snapshot contains no image, serial number, file name or slot name.

One positive timeout in milliseconds covers all bulk operations including protocol teardown. Android’s synchronous connection and interface management have separate OS timing. An interrupt is observed between transfers. Partial input is reassembled across bulk reads. A short command, mismatched ID, malformed frame, timeout or lost session stops further traffic on an uncertain stream. The interface is still released and the connection closed. Do not automatically retry after a failure. Let the owner reconnect.

## Rehearse without a camera

From this folder, using JDK 17 and no Android runtime, run the same transport over the [simulated body](src/test/java/dev/fujikit/usb/SimulatedCamera.java).

```sh
build="$(mktemp -d)"
javac --release 8 -Xlint:all -Werror -d "$build" \
  src/main/java/dev/fujikit/usb/*.java src/test/java/dev/fujikit/usb/*.java
java -cp "$build" dev.fujikit.usb.RecipeReaderTest
```

The [tests](src/test/java/dev/fujikit/usb/RecipeReaderTest.java) check every command, fragmented and coalesced frames, unavailable fields, wrong identity and mode, stale sessions, malformed input, interrupted I/O, a shared deadline and cleanup failures. They provide no evidence about Android hardware behavior.

The [JVM platform doubles](checks/usb-platform/) exercise the SDK-compiled adapter against simulated permission, interface, transfer and release scenarios. Keep these test classes outside every Android source set and published library. They deliberately share package names with the real Android platform.
