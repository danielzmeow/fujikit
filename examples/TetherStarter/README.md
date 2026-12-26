# Retrieve a simulated frame after a lost reply

Run this standalone Swift package on macOS 15 or later with Swift 6. From the FujiKit repository root, run both commands.

```sh
swift run --package-path examples/TetherStarter FujiTetherStarter
swift test --package-path examples/TetherStarter
```

The example uses public FujiKit APIs and generated data. It needs no camera, permissions, photos or network. The demo removes its temporary output on exit.

## What to expect

Two distinct 640 × 480 JPEG test frames arrive before a simulated preview disconnect. Three separate capture rehearsals follow.

| Simulated fault | Check for files | Exposures |
| --- | --- | --- |
| Lost shutter reply | Retrieves the original RAF and JPEG | 1 |
| Short JPEG transfer | Downloads both files again and publishes one pair | 1 |
| Camera busy at release | Finds no complete pair. Publishes nothing. | 0 |

Each saved JPEG is a grayscale fixture. The RAF has a synthetic header and filler. It cannot be developed into a photograph.

## Try the flows in your client

Use [the capture function](Sources/FujiTetherStarter/Demo.swift) with an app-owned `FakeTetherCamera`. Replace the demo's approval closure with a user choice. Keep the same instance if the user wants to check later. A **Check for files** action calls `FujiTether.recover`, including after an interrupted save. A new fake would simulate a different camera. See [the recovery contract](../../docs/TETHER.md#recover-files-after-an-interruption) for cancellation and concurrency.

Copy [PreviewFeed.swift](Sources/FujiTetherStarter/PreviewFeed.swift) into a test target to exercise a preview UI. Consume `frame.jpeg` in a `for try await frame in PreviewFeed()` loop. Each request produces one frame with a moving marker. Slow consumers accumulate no backlog. Cancel the task when the view disappears. Set `disconnectAfter` to stop the feed with an error, and create a fresh feed to reconnect.

The test pattern runs independently of the capture simulator. It exercises display and cancellation logic only. It does not emulate live-view PTP traffic, camera buffer pressure or release timing.
