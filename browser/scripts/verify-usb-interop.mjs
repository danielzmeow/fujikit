/**
 * Optional offline check after npm ci && npm run build, from browser/:
 *   node scripts/verify-usb-interop.mjs /path/to/website
 *
 * Use a reviewed https://github.com/alii/website checkout at
 * bb39eb1273decdd0d9d99fcd456f3939d20b1597. No upstream install or build.
 * Only the five pinned src/fuji files below enter the temporary compiler
 * directory. The original Camera client runs against an in-memory USB device.
 */
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import ts from 'typescript'
import { SimulatedCamera, simulatedRAF, simulatedUSB } from '../dist/simulator.js'

if (process.argv.length !== 3) throw Error('Expected the path to the pinned website checkout')
const pins = {
  'camera.ts': 'e33d173028c8080aad06ff06a37478fbaf705d7ce91f6617d0c88ea6a8c0040b',
  'develop.ts': '324f6cde199e66a4562142bfb8bcb81a9b417c8f7fb0a763bf18fdc510a3f0e5',
  'ptp.ts': '2f28000104ef2595d5f051137e6f1eb5df20bdd25070623ffca22b7bf268e191',
  'settings.ts': '4a9810236afbdf6d9f57c66b9996d9b31cdba072bb8bb701ad1caab7eb2ca664',
  'webusb.d.ts': '765df13b0d454988f561dde4f2a350c641edef8e01b1554bb60fcfdbdcdf9584',
}

async function compileClient(dir) {
  for (const [filename, pin] of Object.entries(pins)) {
    const bytes = readFileSync(join(process.argv[2], 'src/fuji', filename))
    assert.equal(createHash('sha256').update(bytes).digest('hex'), pin, 'Unexpected revision of ' + filename)
    writeFileSync(join(dir, filename), bytes)
  }
  // Compile a real call against the upstream USB declarations and our built SDK.
  const sdk = fileURLToPath(new URL('../dist/simulator.js', import.meta.url)).replaceAll('\\', '/')
  writeFileSync(join(dir, 'package.json'), '{"type":"commonjs"}')
  writeFileSync(
    join(dir, 'probe.ts'),
    [
      "import {Camera} from './camera'",
      'import type {simulatedUSB} from ' + JSON.stringify(sdk),
      'export function connect(usb: ReturnType<typeof simulatedUSB>) {',
      "  return Camera.connect(usb, () => { throw Error('Unexpected USB contention') })",
      '}',
    ].join('\n')
  )
  const program = ts.createProgram([join(dir, 'probe.ts'), join(dir, 'webusb.d.ts')], {
    strict: true,
    types: [],
    noEmitOnError: true,
    target: ts.ScriptTarget.ES2022,
    module: ts.ModuleKind.CommonJS,
    moduleResolution: ts.ModuleResolutionKind.Node10,
  })
  const { emitSkipped, diagnostics } = program.emit()
  if (emitSkipped) throw Error(ts.formatDiagnostics(diagnostics, ts.createCompilerHost({})))
  return import(pathToFileURL(join(dir, 'probe.js')).href)
}

async function verify(connect) {
  const camera = new SimulatedCamera()
  const client = await connect(simulatedUSB(camera))
  const chrome = new Map([[0xd192, 11]])
  try {
    assert.equal(client.model, 'X100VI')
    const slots = await client.readAll()
    assert.equal(slots.length, 7)
    assert.notEqual(slots[2].settings.get(0xd192), 11)
    const saved = await client.write(3, 'Paper', chrome)
    assert.equal(saved.name, 'Paper')
    assert.equal(saved.settings.get(0xd192), 11)
    const pictures = []
    await client.develop(
      simulatedRAF(),
      [
        ['stock', null],
        ['chrome', chrome],
      ],
      (id, picture) => pictures.push({ id, picture })
    )
    assert.deepEqual(
      pictures.map((p) => p.id),
      ['stock', 'chrome']
    )
    const bytes = await Promise.all(
      pictures.map(async ({ picture }) => {
        assert.equal(picture.type, 'image/jpeg')
        const jpeg = new Uint8Array(await picture.arrayBuffer())
        assert.deepEqual([...jpeg.slice(0, 2), ...jpeg.slice(-2)], [255, 216, 255, 217])
        return jpeg
      })
    )
    assert.deepEqual(bytes[0], bytes[1]) // identical placeholders, no color claim
  } finally {
    await client.close()
  }
  assert.equal(camera.selected, 1)
  const failure = new SimulatedCamera({ ignore_writes: ['d192'] })
  const second = await connect(simulatedUSB(failure))
  try {
    await assert.rejects(second.write(3, 'Paper', chrome), /didn.t save everything.*d192/)
  } finally {
    await second.close()
  }
  console.log('alii/website bb39eb1 · strict TypeScript compatibility and simulated WebUSB session')
  console.log('7 slots, C3 write and readback, cursor restored, 2 placeholder JPEGs, ignored write detected')
}

const dir = mkdtempSync(join(tmpdir(), 'fujikit-usb-client-'))
try {
  await verify((await compileClient(dir)).connect)
} finally {
  rmSync(dir, { recursive: true, force: true })
}
