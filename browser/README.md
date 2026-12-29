# FujiKit Web

A small TypeScript SDK for browser camera apps. Read a seven-slot X100VI backup, share recipes with another editor or use a camera to develop one RAF across several looks. The simulator also works with an existing WebUSB client. No runtime dependencies, server, network requests or telemetry.

**Developer preview.** Our WebUSB path has been tested with virtual devices. Testing on a physical camera is still pending. The [Swift firmware records](https://github.com/maam00/fujikit/tree/main/records) are the allowlist for this preview. They cover the native client.

## Try it in a minute

[Open the simulator](https://maam00.github.io/fujikit/lab/#simulator) or [download the offline kit](https://github.com/maam00/fujikit/releases/download/web-v0.1.0-preview.1/FujiKit-Web.zip) and open **FujiKit-Lab.html**. Choose a look, select **Test USB** and press **Run test** to exercise a C7 write and restore on a simulator. Choose **Ignored name change** and repeat to see a failed verification. Under **Batch RAW**, **Rehearse batch** runs three synthetic files through the checked looks. Simulator JPEGs are identical gray placeholders. No camera required.

Drag across the reference photo to compare the camera's Provia JPEG with a software preview of the selected base simulation. Custom settings are listed separately. The photo stays fixed when you import your own backup. [Image and preview credits](https://github.com/maam00/fujikit/blob/main/browser/THIRD_PARTY_NOTICES.md).

- **Already using a recipe website?** Download a backup from [Alistair's app](https://alistair.sh/fuji), then choose **Import JSON** in the lab. Inspect each slot and export a FujiKit Recipe Archive v2, or export the whole collection to the Swift CLI. Keep your original file.
- **Building a client?** Run `node starter.mjs` in the extracted kit with Node 22 or newer. It exercises the virtual USB device, slot restore and batch pipeline with zero installation. The kit also includes ESM and TypeScript declarations under `dist/`.
- **Working in this repository?** From `browser/`, run `npm ci && npm run demo`. The printed URL serves the lab on loopback. `npm run kit` builds an offline zip in `dist/`. This package is independent of SwiftPM and the native CLI.

For an existing project, install this version directly from the GitHub release. The same npm tarball is included in the offline kit.

```sh
npm install https://github.com/maam00/fujikit/releases/download/web-v0.1.0-preview.1/maam00-fujikit-web-0.1.0-preview.1.tgz
```

## Test your existing WebUSB app

Inject the virtual device in place of the browser's USB provider. You can keep your own application code and PTP implementation. For example, this matches the connection signature in [Alistair's camera client](https://github.com/alii/website/blob/bb39eb1273decdd0d9d99fcd456f3939d20b1597/src/fuji/camera.ts).

```ts
import {SimulatedCamera, simulatedUSB} from '@maam00/fujikit-web/simulator'

// Camera is the existing application's class.
const body = new SimulatedCamera({ignore_writes: ['d192']})
const camera = await Camera.connect(simulatedUSB(body), () => {})
try {
  const slots = await camera.readAll()
  console.log(slots.length, body.commands.length)
} finally {
  await camera.close()
}
```

Create a fresh instance per test. `simulatedUSB` implements the PTP bulk subset used here. You can instead pass a `SimulatedCamera` directly to `connectTransport` to skip USB framing. See [the reference trace](https://github.com/maam00/fujikit/tree/main/conformance) for the wire representation.

| Configure a virtual camera | What to check |
| --- | --- |
| `{ignore_writes:['d18c']}` | The selection stays put. The caller must stop before changing a slot. |
| `{ignore_writes:['d192']}` | A changed simulation gets an OK response but fails readback. |
| `{reject_props:['d1a2']}` | A rejected clarity setting must surface as an error. |
| `{disconnect_on_write:11}` | The eleventh property set, including selections, disconnects the device. |
| `{firmware:'1.33'}` | The SDK limits this version to identification. |
| `{stuckRender:true}` or `{corruptJpeg:true}` | Timeout or output validation prevents a false success. |

## Bring a backup into FujiKit

```ts
import {parseBackup, stringifyBackup, slotToArchive, archiveToSlot, toCLIBackup} from '@maam00/fujikit-web'

const original = parseBackup(new Uint8Array(await file.arrayBuffer()))
const slot = original.slots[0]
const {archive, losses} = slotToArchive(slot, {allowLossy:true})
if (losses.length) console.warn(losses) // display these before accepting a conversion
const converted = archiveToSlot(archive, slot.number)
const cliJSON = toCLIBackup(original)
const originalJSON = stringifyBackup(original)
```

The default conversion refuses any loss. Review the returned list before using a lossy result. Import preserves unrecognized slot words, including values that cannot be safely written. A missing color dial on monochrome looks requires explicit approval to project a neutral value. Use the original backup for recovery. A v2 recipe describes a look. It cannot represent every piece of camera state.

The lab accepts `fuji-slots`, FujiKit CLI slot JSON, a single v2 archive and one to seven looks from [Recipe Exchange](https://maam00.github.io/fujikit/recipes/). Use `parseRecipes(bytes)` to convert a v1 look or pack into an ordered array of v2 archives. Recipe notes survive recipe export. Camera slots have no notes field. For day or moment plans, extract a look in the editor first. Slot names must be printable ASCII, up to 25 characters. A CLI export deliberately lacks a serial or firmware, so use it for offline conversion only. Inspect C1 using `fuji recipe-archive from-slot fuji-cli-slots.json 1`. The inverse SDK call is `fromCLIBackup`. Review any losses before discarding metadata.

When a name exceeds the slot format, the Lab shows the alias it will use in slot files. **Export recipe** keeps the full name. After reading a camera and opening another file, **Original camera backup** still saves the captured bank, even after disconnect. **Save imported slots** exports the displayed file separately. Save your camera backup before resetting the demo, connecting another camera or closing the tab.

To open an exported recipe in the matching Recipe Exchange editor, choose **Check JSON** and **Open file**. Download keeps the v2 archive intact. To use the v1 editor, review any settings that would change or disappear, then choose **Edit a v1 copy**.

From `browser/`, `npm run test:browser` checks the offline Lab and the editor in Chrome with network access disabled. Set `FUJIKIT_SITE_DIR` to the absolute path of a staged Pages directory to check its `lab/` and `recipes/` builds together.

## Connect an X100VI

Use a desktop Chromium browser with WebUSB on HTTPS or localhost. Select **USB RAW CONV./BACKUP RESTORE**, use a data cable and quit other camera software. A system driver can prevent a browser from claiming the interface. Start the picker from a user action. This preview recognizes X100VI firmware **1.10, 1.31 and 1.32**. Other versions and models permit identification only. Allow access only to an app you trust.

```ts
import {connect, stringifyBackup} from '@maam00/fujikit-web'

button.onclick = async () => {
  const camera = await connect()
  try {
    console.log(camera.info)
    if (camera.info.supported) {
      const document = stringifyBackup(await camera.backup())
      // Save this private file locally.
    }
  } finally {
    await camera.close()
  }
}
```

Reading slots moves the edit cursor, verifies each selection and attempts to restore the original cursor. The exported file covers names and look properties D190–D1A2 only. It excludes image quality, size, network credentials, camera identity beyond model and the rest of the camera configuration. Keep a full manufacturer's backup as well. A disconnected camera can remain on the last cursor.

### Write and restore a look

The lab's **Run test** always operates on a disposable virtual camera. For a real device, your application must independently enable writes, confirm the exact slot with the owner and supply a storage callback. Test on a spare, already initialized slot. First use of an empty slot can initialize unrelated settings in camera firmware.

```ts
const camera = await connect({allowWrites:true, protectedSlots:[1,2,3,4,5,6]})
try {
  const result = await camera.writeRecipe(7, {
    name:'Chrome', settings:{d192:11}
  }, {saveBackup: async json => {
    // Your app saves a new, durable, private copy and confirms its contents.
    return await saveAndVerifyNewFile(json)
  }})
  console.log(result.after.slots[6], result.notes)
} finally {
  await camera.close()
}
```

`saveAndVerifyNewFile` is application code. A browser download starting cannot prove a successful save. Return true only after storage succeeds. The SDK snapshots the seven current looks first. It stops on refusal, failed verification or disconnection and leaves recovery under your control. If interrupted, inspect all slots before doing anything else. After explicit confirmation, call `camera.restoreSlot(original, 7, {saveBackup})` in a fresh write-enabled session. This restores one look and captures another recovery copy. The format identifies only the model. Confirm the intended body yourself.

Settings are unsigned 16-bit property words keyed by lowercase four-digit hex. Prefer `archiveToSlot` over manual encoding. A partial look requires a simulation. Unspecified settings remain in place, subject to camera mode gates. Changing dynamic range or tones requires priority off. The SDK refuses incomplete restore data, ambiguous DR Auto readbacks and changes it cannot safely reverse. A successful result verifies the look fields of all seven slots in the session. Power-cycle persistence is a separate hardware check.

### Batch development

Use `connect({allowDevelop:true})` from a click handler. The lab can also save a batch into a fresh local folder with a per-file receipt. Select the RAFs **after** connecting and importing any looks.

```ts
const camera = await connect({allowDevelop:true})
try {
  const looks = (await camera.backup()).slots.slice(0,2)
  for await (const photo of camera.developBatch(files, looks, {signal})) {
    await saveNewJPEG(photo.filename, photo.jpeg, photo.notes)
  }
} finally {
  await camera.close()
}
```

Here `files` is an iterable of browser Files, `signal` is an AbortSignal and `saveNewJPEG` is your output handler. Each RAF uploads once. Each look starts with its original D185 profile. The iterator reserves the session until completion or early exit. Await file persistence before requesting the next image. Filenames are unique within a batch. Keep existing folders separate. For one frame, call `camera.develop(bytes, settings, {onNote:console.warn})`.

The X100VI processor generates physical results. The SDK requires a matching RAF and checks for a single fresh output handle, JPEG structure and browser decoding. A shot's dynamic range can limit the requested look. Check notes for adjustments and experimental monochrome toning. The browser issues no DeleteObject commands. If the body retains a previous handle or stops producing fresh ones, the batch stops. Reconnect before retrying. Actual repeated conversion and available temporary storage need hardware testing.

## Reproduce the checks

From the repository's `browser/` folder, use Node 22 or later and desktop Chrome. The tarball contains the compiled library. The source checkout contains the tests, dev tools and shared fixtures.

```sh
npm ci
npm test
npm run test:browser
# Optional, after building the Swift CLI at the repository root
FUJIKIT_TEST_CLI=../.build/debug/fuji npm test
# Optional, keep local RAFs out of source control
FUJIKIT_RAF=/path/to/X100VI.RAF npm run test:browser
```

The Chrome test uses an isolated profile and a virtual USB device. The optional RAF goes only to that simulator. It checks the real input validation, chunked uploads, double-render path and in-memory output handling.

For the independent compatibility checks, use a trusted local [website checkout at bb39eb1](https://github.com/alii/website/tree/bb39eb1273decdd0d9d99fcd456f3939d20b1597) with Zod 4.6.7 installed. The checks verify source bytes against pinned hashes and run the reviewed client locally. They never contact the author.

```sh
node scripts/verify-usb-interop.mjs /path/to/website
FUJIKIT_TEST_CLI=../.build/debug/fuji node scripts/verify-interop.mjs /path/to/website
```

The first runs the original camera client against the simulated USB device. The second checks 74 looks in 11 backups against the original reader and the local Swift CLI. These tests establish compatibility with a specific revision. They imply no endorsement or adoption.

FujiKit is independent of FUJIFILM. See LICENSE and THIRD_PARTY_NOTICES.md.
