import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { spawnSync } from 'node:child_process'
import { cases } from '../../conformance/recipe-archive-v2/cases.mjs'
import { decode } from '../../conformance/recipe-archive-v2/archive.mjs'
import {
  archiveToSlot,
  slotToArchive,
  stringifyBackup,
  parseBackup,
  parseArchive,
  parseRecipes,
  stringifyArchive,
  toCLIBackup,
  fromCLIBackup,
} from '../dist/backup.js'
import { validateSettings } from '../dist/protocol.js'

const read = (name) => readFileSync(new URL('../../' + name, import.meta.url))
const sample = parseArchive(read('conformance/recipe-archive-v2/examples/white-priority.json'))
const vectors = JSON.parse(read('Tests/FujiKitTests/Fixtures/slot-write-vectors.json'))
const format = 'fujikit.recipe-archive.v2'
const consent = { allowLossy: true }
const settings = {
  d190: 0,
  d191: 1,
  d192: 11,
  d193: 65496,
  d194: 0,
  d195: 2,
  d196: 2,
  d197: 1,
  d198: 1,
  d199: 0x8020,
  d19a: 1,
  d19b: 65534,
  d19d: 65531,
  d19e: 10,
  d19f: 0,
  d1a0: 65526,
  d1a1: 0x4000,
  d1a2: 0,
}
const slot = { number: 3, name: 'Window Light', settings }
const backup = { kind: 'fuji-slots', model: 'X100VI', slots: [slot] }
const makeSlot = (changes) => ({ ...slot, settings: { ...settings, ...changes } })
const portable = { ...sample, recipe: { ...sample.recipe, why: '' } }

test('Recipe Exchange v1 singles and packs preserve notes and enforce original byte validation', () => {
  const bytes = read('examples/recipes/classic-chrome-day.json')
  const pack = JSON.parse(bytes)
  assert.deepEqual(
    parseRecipes(bytes),
    pack.map((recipe) => ({ format, recipe, extras: {} }))
  )
  const { why, ...first } = pack[0]
  assert.equal(parseRecipes(JSON.stringify(first))[0].recipe.why, '')
  const raw = JSON.stringify(first)
  assert.throws(() => parseRecipes(raw.replace('{', '{"name":"other",')), /Duplicate/)
  assert.throws(() => parseRecipes(raw.replace('-0.5', '-5e-1')), /exponent/)
  assert.throws(() => parseRecipes('[]'), /seven/)
  assert.throws(() => parseRecipes(JSON.stringify(Array(8).fill(first))), /seven/)
  assert.throws(() => parseRecipes(JSON.stringify({ ...first, why: null })))
  assert.throws(() => parseRecipes(JSON.stringify({ ...first, unknown: 4 })))
  assert.throws(() => parseArchive(raw))
})

test('Recipe Archive v2 corpus agrees with the shared reader, including original input bytes', () => {
  const suite = cases()
  assert.ok(suite.length >= 54)
  for (const item of suite) {
    const input = Buffer.from(item.raw ?? JSON.stringify(item.document))
    if (!item.valid) assert.throws(() => parseArchive(input), item.id)
    else {
      const encoded = stringifyArchive(parseArchive(input))
      // Canonicalize the negative zero case like the wire comparator.
      assert.deepEqual(decode(encoded), JSON.parse(JSON.stringify(decode(input))), item.id)
    }
  }
})

test('fuji-slots round trip retains seven slots, order, unnamed slots and future words', () => {
  const slots = [7, 2, 4, 5, 1, 3, 6].map((number) => ({
    number,
    name: number === 3 ? '' : 'C' + number,
    settings: { ...settings, d1af: 65535 },
  }))
  const fixture = { ...backup, slots }
  assert.deepEqual(parseBackup(Buffer.from(stringifyBackup(fixture))), fixture)
  assert.deepEqual(JSON.parse(stringifyBackup(parseBackup(JSON.stringify(fixture)))), fixture)
  assert.deepEqual(parseBackup(stringifyBackup({ ...backup, slots: [] })).slots, [])
  assert.throws(() => toCLIBackup({ ...backup, slots: [] }))
  assert.throws(() => toCLIBackup(fixture), /non-slot/)
  assert.throws(() => slotToArchive(slots[0]), /d1af/)
  assert.match(slotToArchive(slots[0], consent).losses[0], /d1af/)
  assert.throws(() => validateSettings(slots[0].settings), /d1af/)
})

test('refuse malformed slot data before conversion, including duplicate and rounded keys', () => {
  const text = JSON.stringify(backup)
  for (const input of [
    text.replace('"d190":', '"d19\\u0030":2,"d190":'),
    text.replace('"d190":0', '"d190":0.000000000000000001'),
    text.replace('"d190":0', '"d190":1e2'),
    text.replace('"d190":0', '"d190":0.5'),
    text.replace('"settings":{', '"settings":{"__proto__":4,'),
    '\ufeff' + text,
    text.replace('"d190"', '"D190"'),
    text.replace('"d190"', '"d18f"'),
    text.replace('"Window Light"', '"\\ud800"'),
    text + ' '.repeat(1 << 20),
  ])
    assert.throws(() => parseBackup(input))
  for (const item of [
    { ...backup, kind: 'wrong' },
    { ...backup, model: '' },
    { ...backup, model: 1 },
    { ...backup, extra: 'unknown' },
    { ...backup, slots: [slot, slot] },
    { ...backup, slots: Array(8).fill(slot) },
    ...[
      { ...slot, number: 0 },
      { ...slot, number: 8 },
      { ...slot, number: '2' },
      { ...slot, name: '氷' },
      { ...slot, name: 'name\n' },
      { ...slot, name: 'x'.repeat(26) },
      { ...slot, settings: [] },
      { ...slot, settings: null },
      { ...slot, settings: 1 },
      { ...slot, settings: new Map([[0xd192, 11]]) },
      ...[true, '2', -1, 65536, 1.5, NaN, null, undefined].map((d192) => makeSlot({ d192 })),
    ].map((value) => ({ ...backup, slots: [value] })),
  ])
    assert.throws(() => stringifyBackup(item))
})

test('v2 to slot preserves overrides, signed values, dormant settings and explicit zeros', () => {
  assert.throws(() => archiveToSlot(sample, 3), /why/)
  const projected = archiveToSlot(sample, 3, consent)
  assert.deepEqual(projected.slot, slot)
  assert.equal(projected.losses.length, 1)
  assert.deepEqual(slotToArchive(slot), { archive: portable, losses: [] })
  assert.deepEqual(decode(stringifyArchive(slotToArchive(slot).archive)), portable)
  assert.deepEqual(archiveToSlot(portable, 3), { slot, losses: [] })
  const ancient = { ...portable, recipe: { ...portable.recipe, name: '氷' } }
  assert.throws(() => archiveToSlot(ancient, 1, consent), /ASCII/)
  assert.throws(() => archiveToSlot(ancient, 1, { name: 'Ice' }), /name/)
  assert.equal(archiveToSlot(ancient, 1, { ...consent, name: 'Ice' }).slot.name, 'Ice')
  const plain = archiveToSlot({ ...portable, extras: {} }, 3).slot
  for (const key of ['d191', 'd193', 'd194', 'd198', 'd19c']) assert.ok(!Object.hasOwn(plain.settings, key))
  assert.deepEqual(slotToArchive(plain).archive.extras, {})
})

test('Swift slot-write goldens agree word for word for all selected settings', () => {
  assert.ok(vectors.length >= 4)
  for (const { recipe, slot: number, writes } of vectors) {
    const archive = { format, recipe, extras: { smooth_skin: 'Off', d_range_priority: 'Off' } }
    const result = archiveToSlot(archive, number).slot
    validateSettings(result.settings)
    for (const { id, hex } of writes.slice(2)) {
      assert.equal(
        result.settings[id.slice(2)],
        Buffer.from(hex, 'hex').readUInt16LE(),
        recipe.name + ' ' + id
      )
    }
    assert.deepEqual(slotToArchive(result).archive, archive)
  }
})

test('all 20 simulations, every NR step, white balance, effects and priority survive projections', () => {
  for (const [key, values] of Object.entries({
    d192: Array.from({ length: 20 }, (_, i) => i + 1),
    d191: [0, 1, 2, 0x8000],
    d190: [0, 100, 200, 400],
    d193: [0, 180, 65536 - 180],
    d194: [0, 180, 65536 - 180],
    d195: [1, 2, 3, 4, 5],
    d196: [1, 2, 3],
    d197: [1, 2, 3],
    d198: [1, 2, 3],
    d199: [2, 4, 6, 8, 0x8001, 0x8002, 0x8003, 0x8006, 0x8007, 0x8020, 0x8021],
    d1a1: Array.from({ length: 9 }, (_, i) => i << 12),
  })) {
    for (const value of values) {
      const input = makeSlot({ [key]: value, d19c: 6500 })
      const { archive } = slotToArchive(input)
      const result = archiveToSlot(decode(stringifyArchive(archive)), 3).slot
      validateSettings(result.settings)
      assert.deepEqual(result, input, key + '/' + value)
    }
  }
})

test('only known losses are actionable, missing or unknown active properties always fail', () => {
  assert.throws(() => slotToArchive(makeSlot({ d19c: 0 })), /kelvin/)
  for (const change of [
    { d190: 300 },
    { d191: 3 },
    { d192: 21 },
    { d193: 5 },
    { d195: 0 },
    { d196: 0 },
    { d199: 0x8008 },
    { d199: 0x8007 },
    { d19c: 2501 },
    { d19e: 25_000 },
    { d19f: 25 },
    { d19b: 10 },
    { d1a1: 1 },
    { d1a2: 60 },
  ])
    assert.throws(() => slotToArchive(makeSlot(change), consent))
  for (const key of ['d192', 'd190', 'd195', 'd196', 'd19a', 'd19d', 'd19f', 'd1a1', 'd1a2']) {
    const input = makeSlot({})
    delete input.settings[key]
    assert.throws(() => slotToArchive(input, consent))
  }
  for (const d195 of [6, 7]) {
    const input = makeSlot({ d195, d192: 13, d190: 65535 })
    delete input.settings.d19f
    assert.throws(() => slotToArchive(input), /grain_size/)
    const { archive, losses } = slotToArchive(input, consent)
    assert.equal(archive.recipe.grain, 'Off')
    assert.equal(archive.extras.dynamic_range, 'Auto')
    assert.equal(archive.recipe.color, 0)
    assert.equal(losses.length, 3)
    assert.equal(input.settings.d195, d195)
    assert.ok(!Object.hasOwn(input.settings, 'd19f'))
  }
})

test('Swift CLI backup file conversion is little endian, strict, and excludes camera identity', () => {
  const json = toCLIBackup(backup)
  const cli = JSON.parse(json)
  assert.equal(cli.slots[0].props.find((p) => p.id === 0xd19d).hex, 'fbff')
  assert.equal(cli.slots[0].props.find((p) => p.id === 0xd199).hex, '2080')
  assert.deepEqual(Object.keys(cli).sort(), ['at', 'model', 'slots'])
  assert.deepEqual(fromCLIBackup(json), { backup, at: cli.at, losses: [] })
  cli.serial = 'PRIVATE-ID'
  cli.firmware = '1.31'
  cli.slots[0].props.push({ id: 0xd18e, hex: '0700' }, { id: 0xd18f, hex: '0400' })
  assert.throws(() => fromCLIBackup(JSON.stringify(cli)), /serial/)
  const result = fromCLIBackup(JSON.stringify(cli), consent)
  assert.deepEqual(result.backup, backup)
  assert.equal(result.losses.length, 4)
  assert.ok(!JSON.stringify(result).includes('PRIVATE-ID'))
  const full = structuredClone(cli)
  full.slots[0].props.push({ id: 0xd1a3, hex: '0100' }, { id: 0xd1a4, hex: '0200' })
  const camera = fromCLIBackup(JSON.stringify(full), consent).backup.slots[0]
  assert.deepEqual(camera.settings, { ...settings, d1a3: 1, d1a4: 2 })
  assert.throws(() => validateSettings(camera.settings), /d1a3/)
  assert.throws(() => slotToArchive(camera), /d1a3/)
  assert.deepEqual(slotToArchive(camera, consent).archive, portable)
  for (const prop of [
    { id: 0xd195, hex: '0100' },
    { id: 0xd1a5, hex: '0000' },
    { id: 0xd1a3, hex: '00' },
    { id: 0xd1a3, hex: '0000', rogue: false },
    { id: 0xd1a4, hex: 'zzzz' },
  ]) {
    const copy = structuredClone(cli)
    copy.slots[0].props.push(prop)
    assert.throws(() => fromCLIBackup(JSON.stringify(copy), consent))
  }
})

const cli = process.env.FUJIKIT_TEST_CLI
if (cli)
  test('built Swift CLI reads generated backups and emits the same v2 archive', () => {
    for (const source of [
      slot,
      ...vectors.map(({ recipe, slot }) => archiveToSlot({ format, recipe, extras: {} }, slot).slot),
    ]) {
      const input = toCLIBackup({ ...backup, slots: [source] })
      const result = spawnSync(cli, ['recipe-archive', 'from-slot', '-', String(source.number)], {
        input,
        encoding: 'utf8',
        timeout: 5000,
      })
      assert.equal(result.status, 0, result.error?.message ?? result.stderr)
      assert.deepEqual(parseArchive(result.stdout), slotToArchive(source).archive)
    }
  })
