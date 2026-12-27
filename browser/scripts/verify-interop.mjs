/**
 * Optional offline integration check. Run from browser/ after npm ci and npm run build.
 *
 *   FUJIKIT_TEST_CLI=../.build/debug/fuji node scripts/verify-interop.mjs /path/to/website
 *
 * Use a trusted local https://github.com/alii/website checkout at
 * bb39eb1273decdd0d9d99fcd456f3939d20b1597 with zod 4.6.7 installed.
 * Alternatively supply a directory containing only the three pinned src/fuji/*.ts
 * files below and node_modules/zod. Omit FUJIKIT_TEST_CLI to run without Swift.
 * Executes only the pinned app modules and their installed Zod dependency.
 * Downloads nothing, opens no USB device and saves no images or recipe data.
 */
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import ts from 'typescript'
import {
  archiveToSlot,
  connectTransport,
  parseArchive,
  parseBackup,
  slotToArchive,
  stringifyBackup,
  toCLIBackup,
} from '../dist/index.js'
import { SimulatedCamera, simulatedRAF } from '../dist/simulator.js'

if (process.argv.length !== 3) throw Error('Expected the path to the pinned website checkout')
const root = resolve(process.argv[2])
const zod = join(root, 'node_modules/zod')
assert.equal(JSON.parse(readFileSync(join(zod, 'package.json'), 'utf8')).version, '4.6.7')
const pins = {
  backup: '3d0cf0cf7fb66d48a423bf5e965419b69783c7ce268df347aff2f236e56cf36b',
  settings: '4a9810236afbdf6d9f57c66b9996d9b31cdba072bb8bb701ad1caab7eb2ca664',
  recipes: '455467e438f31c5a9b9a6c6feeca93736401b7d8e075ecc7ab59d451ccacfb8c',
}
// Compile only the reviewed bytes, in memory. Resolve the two imports manually
// so Node needs no loader, no upstream build and no generated fixture files.
function moduleURL(name, imports = {}) {
  const bytes = readFileSync(join(root, 'src/fuji', name + '.ts'))
  assert.equal(createHash('sha256').update(bytes).digest('hex'), pins[name], 'Unexpected revision of ' + name)
  let { outputText } = ts.transpileModule(bytes.toString('utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.ES2022 },
  })
  for (const [from, to] of Object.entries(imports)) {
    assert.ok(outputText.includes("from '" + from + "'"))
    outputText = outputText.replace("from '" + from + "'", 'from ' + JSON.stringify(to))
  }
  return 'data:text/javascript;base64,' + Buffer.from(outputText).toString('base64')
}
const { toBackup, fromBackup } = await import(
  moduleURL('backup', { zod: pathToFileURL(join(zod, 'index.js')).href })
)
const { choices } = await import(moduleURL('recipes', { './settings': moduleURL('settings') }))
assert.equal(choices.length, 74)

const cli = process.env.FUJIKIT_TEST_CLI
const model = 'X100VI'
const camera = await connectTransport(new SimulatedCamera({ reject_color_in_monochrome: true }), {
  allowWrites: true,
  allowDevelop: true,
})
assert.ok(camera.info.simulated)
const looks = []
let files = 0,
  strict = 0,
  reviewed = 0,
  swift = 0,
  restored = 0,
  renders = 0
try {
  const original = await camera.backup()
  for (let i = 0; i < choices.length; i += 7) {
    const slots = choices.slice(i, i + 7).map(({ name, settings }, j) => ({ name, settings, number: j + 1 }))
    const backup = parseBackup(toBackup(model, slots))
    assert.deepEqual(fromBackup(stringifyBackup(backup)), { model, slots })
    files++
    for (const source of backup.slots) {
      const { archive, losses } = slotToArchive(source, { allowLossy: true })
      const projected = archiveToSlot(archive, source.number).slot
      for (const [key, word] of Object.entries(source.settings)) assert.equal(projected.settings[key], word)
      if (losses.length) {
        assert.throws(() => slotToArchive(source), /d19f/)
        assert.deepEqual(losses, ['d19f absent under monochrome, using neutral'])
        assert.equal(projected.settings.d19f, 0)
        reviewed++
      } else {
        assert.deepEqual(projected, source)
        strict++
      }

      if (cli) {
        const args = ['recipe-archive', 'from-slot', '-', String(source.number)]
        if (losses.length) args.push('--allow-loss')
        const result = spawnSync(cli, args, { input: toCLIBackup(backup), encoding: 'utf8', timeout: 5000 })
        assert.equal(result.status, 0, result.error?.message ?? result.stderr)
        assert.deepEqual(parseArchive(result.stdout), archive)
        swift++
      }
      const saves = []
      const options = {
        saveBackup(text) {
          saves.push(parseBackup(text))
          return true
        },
      }
      const { after } = await camera.writeRecipe(source.number, source, options)
      const readback = fromBackup(stringifyBackup(after)).slots.find((s) => s.number === source.number)
      const expected = slots[source.number - 1]
      assert.equal(readback.name, expected.name)
      for (const [id, word] of expected.settings) assert.equal(readback.settings.get(id), word)
      const result = await camera.restoreSlot(saves[0], source.number, options)
      assert.deepEqual(result.after, original)
      assert.deepEqual(saves, [original, after])
      restored++
      looks.push(source)
    }
  }
  // This exercises batch scheduling and profile conversion. Simulator JPEGs
  // are placeholders and provide no evidence about color or real hardware.
  const inputs = [{ name: 'fixture.RAF', load: () => simulatedRAF() }]
  for await (const result of camera.developBatch(inputs, looks)) {
    assert.equal(result.look, looks[renders].name)
    assert.match(result.filename, /\.REHEARSAL\.jpg$/)
    renders++
  }
  assert.deepEqual(
    { files, strict, reviewed, restored, renders },
    {
      files: 11,
      strict: 68,
      reviewed: 6,
      restored: 74,
      renders: 74,
    }
  )
  assert.equal(swift, cli ? 74 : 0)
} finally {
  await camera.close()
}
console.log('alii/website bb39eb1 · 74 looks in 11 exact fuji-slots round trips')
console.log('68 exact archive projections and 6 monochrome projections with explicit neutral color')
console.log('74 simulated writes, readbacks, restores and placeholder renders')
console.log(cli ? '74 matching Swift CLI projections' : 'No Swift comparison requested')
