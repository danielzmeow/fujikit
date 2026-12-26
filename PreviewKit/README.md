# FujiPreviewKit

Preview 20 measured X100VI looks from **linear, white-balanced camera RGB**. Load the catalog once, decode a frame once and render any number of looks on the CPU. The library has no third-party Swift dependencies, network calls or camera access. Its 8.6 MB of tables are confined to this optional package.

The measurements cover X100VI firmware 1.32, ISO 125, DR100 and unshifted Auto WB. They describe the response of color patches under those conditions. They cannot reproduce the full camera pipeline, including grain, local detail, noise reduction, lens correction or arbitrary custom recipes. Treat the results as approximations, especially for other firmware, lighting and exposure settings.

## Try it with no photos

Run from this directory with Swift 6. Each output must be a new file. On macOS, replace `.ppm` with `.png` for a tagged sRGB image.

```sh
swift test
swift run -c release fuji-preview list
swift run -c release fuji-preview demo
swift run -c release fuji-preview demo classic-chrome demo.ppm
```

The first demo prints the encoded sRGB result for a synthetic 18% neutral. The second writes a neutral ramp and three two-channel gradients.

## Start with an X100VI RAF

Install the [Python benchmark tools](../benchmarks/README.md) first. The exporter uses LibRaw to obtain normalized camera channels. Keep the exported frame private. It contains image pixels even though the container has no EXIF fields.

```sh
fujibench render INPUT.RAF --look classic-chrome --frame --out output
swift run -c release fuji-preview render classic-chrome output/input.fkrgb chrome.ppm
swift run -c release fuji-preview render acros output/input.fkrgb acros.ppm
```

The exporter applies as-shot white balance once and uses half-size reconstruction, fixed white level, no automatic brightness and linear output in the camera's own RGB channels. No sRGB matrix or transfer curve belongs before the table. Already rendered JPEGs, PNGs, Core Image RAW output and gamma-encoded benchmark inputs are incompatible. The Swift package does not decode RAFs.

## Use in a Swift app

Add this directory as a local Swift package and link the **FujiPreviewKit** library product. The minimum deployment targets are iOS 18 and macOS 15. Keep CPU work off your main actor.

```swift
import Foundation
import FujiPreviewKit

func preview(frameURL: URL) throws -> PreviewImage {
    let catalog = try PreviewCatalog.bundled()
    let input = try CameraRGB(interchange: Data(contentsOf: frameURL))
    return try catalog.render(input, using: "classic-chrome")
}
```

For an existing compatible decoder, use `try CameraRGB(model: "X100VI", width: w, height: h, linearRGB: floats)`. The caller supplies the model and color domain. Numeric validation cannot detect a mislabeled buffer. Use `catalog.looks` for identifiers and display names. `PreviewImage.sRGB` is a row-major array of normalized encoded sRGB floats. Do not apply gamma again.

Malformed frames, dimensions, sample values, table data and unknown looks throw `PreviewError`. On Apple platforms, the bundled catalog also verifies the pinned manifest and binary digest using CryptoKit.

## Preview rapid edits

Keep one `InteractivePreview` per editor and decode each sample once. Use stable opaque IDs to associate the samples with your own original RAFs. A session accepts 1–8 distinct IDs and up to 12 million total pixels. Supply the exact firmware from each frame's export receipt.

```swift
import Foundation
import FujiPreviewKit

@MainActor
func makeEditor(catalog: PreviewCatalog, frame: CameraRGB, firmware: String,
                display: @escaping @MainActor @Sendable (PreviewUpdate) -> Void)
    throws -> InteractivePreview {
    let samples = [PreviewSample(id: "A", image: frame, firmware: firmware)]
    return try InteractivePreview(catalog: catalog, samples: samples,
                                  debounce: .milliseconds(60), onUpdate: display)
}
```

Call `let id = editor.submit(.look("classic-chrome"))` or `editor.submit(.correction(profile))` on each edit. Each call returns a fresh UUID. The newest pending edit replaces older ones. The default debounce is 60 ms, adjustable from zero to 60 seconds. A single background worker renders samples in order and checks for cancellation during interpolation.

The main-actor callback delivers `requestID`, `sampleID` and `result`. Display `.approximation(PreviewImage)` as an offline estimate. An explicit client callback can later supply `.refinement(Data)`. A `.failure(stage, error)` ends that stage with a fixed, safe description. `isLast` marks the final update per stage. Superseded requests stop silently. Clear old results when submitting and recheck `editor.currentID` before publishing any additional asynchronous UI work. Capture the view model weakly in callbacks and call `editor.cancel()` on dismissal.

### Optional client refinement

Only call this method from a separate user action. Pass the UUID and an immutable snapshot of the settings **for that edit**. Keep device access, camera compatibility, user consent and full output verification in the client.

```swift
@MainActor
func refineButtonPressed(editor: InteractivePreview, requestID: UUID,
                         renderJPEG: @escaping InteractivePreview.Refinement) -> Bool {
    editor.refine(requestID, using: renderJPEG)
}
```

The closure takes one `PreviewSample` and asynchronously returns complete JPEG bytes. A `true` return from `refine` means the request was queued. A stale ID, second request for an ID or failed preview returns `false`. Each accepted request waits for all offline samples to succeed. The first failure ends the batch without a retry. PreviewKit checks JPEG structure, including frame dimensions, scan data and the end marker. It cannot establish device origin or guarantee decodability.

**Await client cleanup before the closure returns or throws.** The session serializes refinements even if a canceled callback takes time to stop. New offline previews continue in the meantime. Cancellation cannot undo a command already sent. Keep using the same session and enforce exclusivity in your adapter across editors or other clients. A callback that starts background work and returns immediately defeats serialization. Submitting a new edit never carries over the previous refinement request.

## Apply a fitted recipe correction

If you have paired camera renders, `evaluate-looks --fit` saves per-look profiles after scoring. Use the resulting `.correction.json` for the intended recipe. The profile chooses the base simulation from the recorded settings. Swift applies that simulation first, then interpolates the profile's uniform 9 × 9 × 9 grid of absolute encoded sRGB outputs. Monochrome fits repeat a single output value across all three channels.

```sh
fujibench evaluate-looks inventory.json --fit --out fit
swift run -c release fuji-preview correct fit/classic-chrome.correction.json 1.31 output/input.fkrgb corrected.fksrgb
```

Replace the example profile name and firmware. **Use the firmware from the source frame's `output/summary.json`**, preserving trailing zeroes. It must match the profile's training firmware exactly. The `FKCAM001` file itself contains no firmware or decoder metadata, so Swift cannot independently confirm how the frame was made. Use the exporter's default 1,200-pixel long edge and keep its receipt with the frame.

```swift
let profile = try FrozenCorrection(json: Data(contentsOf: profileURL))
let preview = try catalog.render(input, correction: profile, firmware: sourceFirmware)
```

This version accepts `fujibench.correction.v1` from the pinned X100VI catalog, camera stage and benchmark decoder versions (rawpy 0.28.0, LibRaw 0.22.2, OpenCV 5.1.0.95). It rejects incompatible simulation tags, firmware, grids, generic sRGB profiles and synthetic demo profiles. Use only trusted local profiles and keep them private. Validation checks compatibility and cannot verify the training evidence or predict accuracy on a new scene.

## Interchange

Both frame formats have a 16-byte header and no padding. All integers and floats are little-endian.

| Offset | Representation |
| --- | --- |
| 0 | Eight ASCII bytes `FKCAM001` for X100VI linear camera RGB input, or `FKSRG001` for encoded sRGB output |
| 8 | Width as UInt32 |
| 12 | Height as UInt32 |
| 16 | Height × width × 3 Float32 values from 0 through 1, packed RGB, rows from top to bottom |

The maximum is 12,000,000 pixels and 16,384 pixels per dimension. Use `.fksrgb` as the CLI output extension or call `PreviewImage.interchange()` for float output. Only `FKCAM001` is accepted as input.

The bundled [manifest](Sources/FujiPreviewKit/Resources/tables.json) lists looks in storage order. The binary starts with `FKLUT001`, followed by UInt32 grid length 33 and look count 20. An array of 33 Float32 values gives nonuniform knot locations shared by all axes. The remaining Float32 samples form a contiguous `[look, red, green, blue, outputChannel]` array. The renderer interpolates encoded RGB trilinearly between knots.

The [resource notice](Sources/FujiPreviewKit/Resources/NOTICE.txt) includes the source, attribution and MIT permission notice. Retain it when redistributing the tables.
