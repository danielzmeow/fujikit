# Rehearse one tethered frame

Use a simulated camera to test how an app handles focus failure, a lost shutter reply and incomplete transfers. The rehearsal runs entirely on the Mac. **FujiKit has no physical shutter release in this workflow.**

```sh
fuji shoot --rehearse --dest ./frames
fuji shoot --rehearse --dest ./frames --json
```

Each run creates a fresh `REHEARSAL-<UUID>` directory. The two files share the stem `REHEARSAL`. The JPEG is a decodable grayscale fixture. The RAF contains a synthetic header and filler, with no sensor image. Without `--dest`, the output goes under the system temporary directory. The JSON receipt includes `rehearsal`, `frames`, `existingObjects` and a `files` array with local paths and byte counts. Review paths before sharing.

Running `fuji shoot` alone fails. Settings overrides, deletion and live capture options are unavailable.

## Recover a frame after a lost shutter reply

```sh
fuji shoot --rehearse --lost-reply --dest ./frames --json
```

The simulated camera takes one frame but loses the shutter acknowledgement. The CLI checks for files on that same fake, verifies the pair and publishes it once. A successful receipt has `frames: 1` and adds this `recovery` object.

```json
{
  "reason": "releaseUnconfirmed",
  "fullPresses": 1,
  "additionalPresses": 0,
  "recoveredFiles": 2
}
```

`fullPresses` counts full shutter presses across the run. `additionalPresses` counts shutter commands during the file check. The normal rehearsal omits `recovery`. Use `--lost-reply` only with `--rehearse`. It cannot be combined with USB inspection. Running the command again starts a new simulation.

## Inspect a connected camera separately

`fuji shoot --inspect [--json]` uses a real USB connection for a read-only capability check. Run it separately from rehearsal. It never presses the shutter or changes camera settings. An advertised capability alone cannot establish whether a particular firmware focuses, captures and transfers files correctly.

The [GFX100S manual](https://fujifilm-dsc.com/en/manual/gfx100s/menu_setup/connection_setting/) lists USB tether shooting modes. The [X100VI manual](https://app.fujifilm-dsc.com/en-int/manual/x100vi/connections/network_usb_menu/index.html) lists card reader, webcam and RAW conversion/backup modes without a USB tether shooting option. A camera that can develop an existing RAF may have no USB remote shutter.

## Build an offline integration test

From the repository root, run `swift test -j 3 --filter Tether`. To try the CLI from source, use `swift run fuji shoot --rehearse --json`.

The [Swift entry point](../Sources/FujiKit/Tether/FujiTether.swift) takes only a [FakeTetherCamera](../Sources/FujiKit/Tether/FakeTetherCamera.swift). It cannot accept an ImageCapture transport. Each fake can attempt one exposure. Keep that instance alive so the app can check for files after an interrupted transfer.

```swift
import Foundation
import FujiKit

func exerciseCapture(in folder: URL) async throws {
    let camera = FakeTetherCamera(scenario: .releaseReplyLost)
    let frame: FujiTether.Frame
    do {
        frame = try await FujiTether.rehearse(into: folder, using: camera)
    } catch TetherError.releaseUnconfirmed {
        // A retry button can check for files without requesting a second exposure.
        frame = try await FujiTether.recover(into: folder, using: camera)
    }
    for file in frame.saved { print(file.url.lastPathComponent, file.bytes) }
}
```

## Recover files after an interruption

The [runnable Swift example](../examples/TetherStarter) exercises a lost reply, a short download and a busy release. It also includes a local JPEG test pattern for preview UI tests. Run `swift run --package-path examples/TetherStarter FujiTetherStarter`.

1. Keep the same fake and wait for `rehearse` to finish cleanup. After an error, `await camera.canRecover` indicates that the original object list is available for a check. The simulated shutter may have taken zero frames.
2. Offer **Check for files**. Call `recover` with a local folder. After cancellation use a fresh task. You can choose a different folder if the first save failed. Progress can report `waitingForFiles`, `downloading` and `saving`.
3. Show success only when the returned frame has been published. A recovery failure keeps the check available. Stop on persistent errors or ambiguous files. Avoid an automatic retry loop.

Only one recovery can run at a time. A competing caller receives `TetherRecoveryError.inProgress` or, after publication, `.notPending`. Recovery can only list objects and read their metadata and bytes. It rechecks the original pre-release object set, downloads both files in full and uses the same staged save as capture. It never presses the shutter, requests control or deletes an object.

The recovery state lives in the fake and ends when the app discards it or exits. No recovery command spans separate CLI runs. These [recovery tests](../Tests/FujiKitTests/TetherRecoveryTests.swift) use only synthetic objects.

| [Test scenario](../Tests/FujiKitTests/TetherTests.swift) | Expected behavior |
| --- | --- |
| Missing mode, wrong mode, unsupported body or malformed baseline | Stop before requesting control. |
| Focus fails or stalls | Release the half press and return control. |
| Busy or missing shutter acknowledgment | Report uncertainty. Checking the busy fixture finds no pair. Checking the lost-reply fixture retrieves both files. |
| Second file delayed | Poll the object list until the new pair is stable. |
| Interrupted JPEG download | Publish nothing on the first attempt. A new read of the same pair succeeds. |
| Missing file, unexpected object, changing baseline or corrupt JPEG | Publish no pair, including during recovery. |
| Successful transfer | Flush and read back both files, then move the staged directory into place. Never delete a camera object. |

The simulator exchanges PTP datasets in memory. It checks mode D16E, priority D207 and the object list before a simulated half press. It sets D208 and uses InitiateCapture for each press, requires D209 focus confirmation, and identifies new handles with GetObjectHandles. The live-view handle and existing objects are excluded. Bounded polls stand in for elapsed time. The fixture expects one specific RAF/JPEG pair. A real camera could produce different names, formats, counts and focus states.

## Evidence and limits

Adapted from [kostanye/fujikit at d16c8a0](https://github.com/kostanye/fujikit/tree/d16c8a081722bcfc83a233f7d3c8681ff78f3d7b/Sources/FujiKit/Tether) under the [MIT license](https://github.com/kostanye/fujikit/blob/d16c8a081722bcfc83a233f7d3c8681ff78f3d7b/LICENSE), copyright 2026 Dial In contributors. The fork describes a GFX100S 2.13 test. Its protocol notes cite libgphoto2. This port retains the simulated sequence, object checks and verified file handoff. It excludes the fork's hardware transport, automatic deletion and exposure or recipe overrides.

No physical capture has been qualified here. Future hardware work needs separate, model-specific evidence for release acknowledgment, manual focus, interrupted transfers, shutter cancellation, restoring control and distinguishing card objects from temporary files. A successful rehearsal changes no compatibility records.
