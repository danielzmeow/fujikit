# StudioStarter

Try the edit loop for a three-photo recipe editor on macOS 15 or newer with Swift 6. Run these commands from the repository root.

```sh
swift run --package-path examples/StudioStarter
swift test --package-path examples/StudioStarter
```

The executable accepts **no arguments**. It uses only synthetic RGB gradients, three distinguishable fake RAFs and `FakeRawConvCamera`. No photos, USB connection or network access are needed. No files are exported.

## What the run demonstrates

1. [Demo.swift](Sources/StudioStarter/Demo.swift) round-trips three recipe archives and selects Provia, Velvia and Classic Chrome in rapid succession. Only the latest edit delivers previews. All three samples receive a local estimate while the simulated transport is still unopened.
2. The demo simulates one separate **Refine** button press for that edit. One `SharedCameraSession` lends a read-only slot client to check the model, then a RAW converter for each sample. Each workflow finishes before the next starts.
3. [Studio.swift](Sources/StudioStarter/Studio.swift) pairs each sample ID with its original RAF, uses the recipe captured for the selected request, and checks the patch against the uploaded RAF's actual base profile. The converter verifies the full JPEG. The example requires confirmed cleanup before proceeding.

The local estimate uses only the film simulation. The output lists the other recipe fields it omits. The simulated camera returns canned JPEGs, so matching their colors to the previews would be meaningless. The [tests](Tests/StudioStarterTests/StudioTests.swift) inspect the actual uploads, selected simulation, requested shadow adjustment, property writes and cleanup instead.

## Reuse the pattern in an editor

| Responsibility | Integration point |
| --- | --- |
| Local preview | Load [FujiPreviewKit](../../PreviewKit/) once. Keep a small `CameraRGB` frame and exact firmware for each original. Match each opaque ID to the same frame and RAF at import time. For a large collection, resolve originals on demand. |
| Selection | Store the complete `RecipeArchive` alongside the UUID returned by `submit`. Display the unmodeled settings before a refinement. Changing a tone setting can leave the base preview identical while changing the requested camera render. |
| User consent | In your app, call `refine` only from a separate user action for the still-current UUID. Reject stale IDs. Keep the badges for approximations and client JPEGs distinct, and recheck the UUID after asynchronous UI work. |
| Session lifetime | Give one owner exclusive use of a shared session. Keep upload, patch and render together in one `withRAW` workflow. Never retain a borrowed client. Await cleanup, cancel previews on dismissal and close the session on success and error. A failed session needs explicit review before starting a new one. |

The example refuses explicit archive extras, including neutral values, at the v1 downgrade boundary. It also refuses a dormant Kelvin value and any skipped, coerced or overridden setting. For instance, a monochrome recipe may carry color fields that the converter would skip. Keep the archive intact and explain those limitations instead of silently substituting a different recipe. The `.full` D185 layout here follows the batch rehearsal and makes no claim of compatibility with a physical body.

The adapter deliberately accepts only the fake camera. A separate device integration must enforce camera and firmware compatibility, retain the original RAF, keep all SDK checks and validate the camera response. For durable exports, use the SDK's `beforeCleanup` hook to validate and persist bytes before allowing temporary-object cleanup. A canceled operation may have reached the device. Never automatically retry a render or start another session while the previous operation is draining.
