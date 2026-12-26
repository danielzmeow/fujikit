# Share one USB connection across Recipes and RAW

Keep one `SharedCameraSession` per connected camera in the app. Pass that same actor to each feature. In **USB RAW CONV./BACKUP RESTORE** mode, each feature gets a turn that includes connection checks and the entire operation. For example, a slot backup waits until the active RAW workflow has finished uploading, rendering and saving.

[Koma’s shared USB implementation](https://github.com/danielzmeow/Koma/commit/932bc21ac0452ea8af92e8f7309495e28d13fc91) illustrates the need. The existing `SharedPTPTransport` serializes one PTP transaction at a time. Use the new API when several commands need to stay together. Give it a fresh, unopened transport. Do not wrap an existing shared transport.

## Try it offline

```swift
import FujiKit

func rehearseSharing() async throws -> (Int, String) {
    let session = SharedCameraSession(transport: RehearsalSlotCamera(), slotTiming: .immediate)
    let backup = try await session.withSlots { try await $0.readSlots() }
    let model = try await session.withRAW { _, info in info.model }
    await session.close()
    return (backup.slots.count, model) // (7, "X100VI")
}
```

This fake supports slot backups and the RAW connection check. For a synthetic upload and render, create another session with `FakeRawConvCamera()` instead. Never send a rehearsal RAF to a camera. Run the [offline tests](../Tests/FujiKitTests/SharedCameraSessionTests.swift) with `swift test --filter SharedCameraSessionTests`.

## Connect only after the owner chooses USB

`SharedCameraSession.usb()` creates an idle session on the main actor. The first workflow starts discovery. The following function reads camera slots and checks RAW availability. Reading the slots moves the slot selector. It does not replace any recipes.

```swift
import FujiKit

@MainActor
func inspectStudio() async throws -> (SlotBackup, FujiRawConverter.CameraInfo) {
    let session = SharedCameraSession.usb()
    do {
        let backup = try await session.withSlots { try await $0.readSlots() }
        let info = try await session.withRAW { _, info in info }
        await session.close()
        return (backup, info)
    } catch {
        await session.close()
        throw error
    }
}
```

In an app, hold onto the session until the owner disconnects or switches modes. Use a single `withSlots` for a complete edit including backup, validation and readback. The normal [CameraLink](../Sources/FujiKit/CameraLink.swift) write gates and backup obligations still apply. For development, keep `loadRaf`, every `render` for that RAF, and your verified save together inside one `withRAW`. Use the converter’s `beforeCleanup` hook to persist output before camera cleanup. Use a separate connection for [batch development](BATCH-RAW.md).

## Switch to card import

Card import needs **USB CARD READER** mode and its own ImageCapture source. After the user chooses import, call `handoffToCardReader()` outside the workflow. Wait for it to return before asking the owner to disconnect, select USB CARD READER and reconnect. The source does not start browsing until it is used. Only invoke the import after the owner confirms the change.

```swift
import FujiKit

func importAfterModeChange(session: SharedCameraSession, library: ImportLibrary,
                           confirmReconnected: @Sendable () async -> Bool) async throws -> ImportSummary {
    let source = try await session.handoffToCardReader()
    do {
        guard await confirmReconnected() else { throw CancellationError() }
        try Task.checkCancellation()
        let summary = try await PhotoImporter.run(source: source, library: library)
        await source.close()
        return summary
    } catch {
        await source.close()
        throw error
    }
}
```

Handoff drains the owner, closes the old session, stops its USB browser and issues one unopened source. It never changes the camera mode. Close and release the import source before switching back. Select RAW conversion mode on the camera again and create a **new** session. Connect only the intended camera. Identity checks can detect changes to reported model, firmware, manufacturer or serial number, but cannot distinguish bodies that report identical values.

## Handle contention and errors

- Requests wait in arrival order. `queuedCount` excludes the current owner. Cancelling a waiter removes just that request. No USB command is sent on its behalf.
- Await each operation in order within the closure. Return data, never a client. Access to the wire expires on exit. A nested request on the same session throws `nestedWorkflow`. Avoid detached work or any callback that waits for another turn on this session.
- Closing from another task rejects the queue immediately and waits for the owner to finish. Inside a workflow, `close()` requests shutdown on exit. A client’s own `disconnect()` cannot close another feature’s connection.
- An escaping workflow error, transport loss or identity change retires the session and rejects pending work. Cancelling an active task also retires it when its operation exits. If the operation already succeeded its result is preserved. A cancellation cannot undo a completed camera write.
- The session never automatically reopens, replays an edit or retries a whole workflow. Existing limited RAW read retries still apply. Inspect the actual state before asking the owner to reconnect or retry. No physical camera results are implied by these tests.
