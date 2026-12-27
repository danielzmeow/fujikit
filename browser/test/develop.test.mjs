import assert from 'node:assert/strict'
import test from 'node:test'
import { develop, developBatch } from '../dist/develop.js'
import { checkJpeg, checkRaf, rafInfo } from '../dist/raw-image.js'
import { patchRawProfile } from '../dist/raw-profile.js'
import { SimulatedCamera, simulatedRAF } from '../dist/simulator.js'

const model = 'X100VI'
const raw = simulatedRAF()
const photo = { name: 'photo.RAF', load: () => raw }
const classic = { name: 'Classic', settings: { d192: 11 } }
const acros = { name: 'Acros', settings: { d192: 12 } }
const ok = (data) => ({ code: 0x2001, data })
const asWords = (...words) => {
  const bytes = new Uint8Array(4 * words.length)
  words.forEach((n, i) => new DataView(bytes.buffer).setUint32(4 * i, n, true))
  return bytes
}
const list = (...ids) => asWords(ids.length, ...ids)
const collect = async (iterable) => {
  const outputs = []
  for await (const item of iterable) outputs.push(item)
  return outputs
}

// Intercept requests above the USB transport, keeping the normal simulator for state transitions.
function camera(intercept = () => {}) {
  const sim = new SimulatedCamera()
  const calls = []
  return {
    simulated: true,
    calls,
    async request(op, params, body, signal) {
      calls.push({ op, params, body })
      return intercept(op, params, body, signal) ?? sim.request(op, params, body, signal)
    },
  }
}

test('single RAW conversion uploads the exact ObjectInfo and never touches slots or deletes objects', async () => {
  const t = camera()
  const bytes = await develop(t, model, raw, classic.settings)
  assert.equal(bytes.length, 137)
  assert.deepEqual(
    t.calls.map((c) => [c.op, ...c.params]),
    [
      [0x1015, 0xd16e],
      [0x900c, 0, 0, 0],
      [0x900d],
      [0x1015, 0xd185],
      [0x1015, 0xd16e],
      [0x1007, 0xffffffff, 0, 0],
      [0x1016, 0xd185],
      [0x1016, 0xd183],
      [0x1007, 0xffffffff, 0, 0],
      [0x1009, 1],
    ]
  )
  assert.deepEqual(t.calls[1].body, rafInfo(raw.length))
  const info = Buffer.from(rafInfo(0x12345678))
  assert.equal(info.length, 82)
  assert.equal(info.readUInt16LE(4), 0xf802)
  assert.equal(info.readUInt32LE(8), 0x12345678)
  assert.deepEqual(info.subarray(12, 52), Buffer.alloc(40))
  assert.equal(info[52], 13)
  assert.equal(info.toString('utf16le', 53, 79), 'FUP_FILE.dat\0')
  assert.deepEqual(info.subarray(79), Buffer.alloc(3))
  assert.deepEqual(t.calls[2].body, raw)
  assert.deepEqual(t.calls[7].body, Uint8Array.of(1, 0))
})

test('batch streams one RAF at a time, once per photo, with independent looks and collision-free filenames', async () => {
  const t = camera()
  let loads = 0
  const name = '../A:B.RAF'
  async function* photos() {
    loads++
    yield new File([raw], name)
    loads++
    yield { name, load: async () => raw }
  }
  const events = []
  const settings = { d192: 11, d19d: 0xfff6 }
  const batch = developBatch(
    t,
    model,
    photos(),
    [
      { name: '../same', settings },
      { name: '../same', settings: {} },
    ],
    { onProgress: (e) => events.push(e) }
  )
  assert.equal(loads, 0)
  const first = (await batch.next()).value
  assert.equal(loads, 1)
  settings.d192 = 1
  const outputs = [first, ...(await collect(batch))]
  assert.equal(loads, 2)
  assert.equal(new Set(outputs.map((v) => v.filename.toLowerCase())).size, 4)
  for (const item of outputs) assert.match(item.filename, /^[A-Za-z0-9_-]+\.REHEARSAL\.jpg$/)
  assert.deepEqual(
    outputs.map((v) => [v.photoIndex, v.lookIndex]),
    [
      [0, 0],
      [0, 1],
      [1, 0],
      [1, 1],
    ]
  )
  assert.deepEqual(
    events.map((e) => e.stage),
    Array(2).fill(['load', 'upload', 'render', 'ready', 'render', 'ready']).flat()
  )
  assert.equal(t.calls.filter((c) => c.op === 0x900d).length, 2)
  const profiles = t.calls.filter((c) => c.op === 0x1016 && c.params[0] === 0xd185)
  assert.deepEqual(
    profiles.map((c) => {
      const view = new DataView(c.body.buffer)
      return [view.getInt32(541, true), view.getInt32(573, true)]
    }),
    [
      [11, -10],
      [1, 0],
      [11, -10],
      [1, 0],
    ]
  )
})

// Parameter values from FakeRawConvCamera.sampleProfile(). Keep this independent of
// the TypeScript simulator to catch accidental shifts in the D185 offsets.
function swiftProfile() {
  const bytes = Buffer.alloc(625)
  bytes.writeUInt16LE(29)
  bytes[2] = 9
  bytes.write('FF179503', 3, 'utf16le')
  const parameters = [
    0, 2, 7, 7, 4, 0, 400, 0, 20, 2, 2, 1, 0, 0, 0, 0, -10, 0, 10, -10, 0x8000, 1, 2, 0, 0, 2, 0, 0, 0,
  ]
  parameters.forEach((v, i) => bytes.writeInt32LE(v, 509 + i * 4))
  return bytes
}

test('Swift D185 full layout uses signed tone values, positive NR and Kelvin, and preserves untouched bytes', () => {
  const base = swiftProfile()
  const { profile, notes } = patchRawProfile(base, {
    d190: 200,
    d191: 0,
    d192: 11,
    d195: 7,
    d196: 3,
    d197: 1,
    d198: 2,
    d199: 0x8007,
    d19a: 65533,
    d19b: 4,
    d19c: 5800,
    d19d: 65521,
    d19e: 15,
    d19f: 65516,
    d1a0: 40,
    d1a1: 0x8000,
    d1a2: 65486,
  })
  assert.deepEqual(base, swiftProfile())
  assert.deepEqual(notes, [])
  assert.deepEqual(Buffer.from(profile.subarray(0, 513)), base.subarray(0, 513))
  const expected = [
    2, 7, 7, 4, 0, 200, 0, 11, 1, 3, 2, 0x8007, -3, 4, 5800, -15, 15, -20, 40, 0x8000, 1, 2, 0, 2, 1, 0, -50,
    0,
  ]
  expected.forEach((value, i) =>
    assert.equal(new DataView(profile.buffer).getInt32(513 + i * 4, true), value)
  )
})

test('DR, monochrome and WB constraints produce visible notes without leaking settings to the next look', async () => {
  const look = {
    name: 'Mono',
    settings: {
      d190: 100,
      d191: 1,
      d192: 12,
      d193: 65526,
      d194: 20,
      d196: 3,
      d199: 2,
      d19c: 5400,
      d19d: 15,
      d19f: 10,
    },
  }
  const { profile, notes } = patchRawProfile(swiftProfile(), look.settings)
  const field = (i) => new DataView(profile.buffer).getInt32(509 + i * 4, true)
  assert.deepEqual([6, 7, 8, 10, 15, 16, 18, 23, 26].map(field), [400, 1, 12, 2, 0, -10, 0, -10, 20])
  assert.equal(notes.length, 4)
  const strict = new SimulatedCamera()
  await assert.rejects(develop(strict, model, raw, { d190: 400 }), /DR400.*DR200/)
  assert.ok(!strict.commands.some((c) => c.startsWith('set ')))
  const seen = []
  const [first, second] = await collect(
    developBatch(new SimulatedCamera(), model, [photo], [look, classic], { onNote: (n) => seen.push(n) })
  )
  assert.deepEqual(first.notes, seen)
  assert.deepEqual(second.notes, [])
  assert.equal(first.notes.length, 4)
})

test('wrong-model, empty, malformed, synthetic and oversized inputs fail before camera traffic', async () => {
  const t = camera()
  for (const data of [simulatedRAF('X-T5'), new Uint8Array(), new Uint8Array(1024)]) {
    await assert.rejects(develop(t, model, data, {}), /model|RAF/)
  }
  await assert.rejects(develop(t, 'X-T5', simulatedRAF('X-T5'), {}), /X100VI/)
  const huge = {
    name: 'huge.RAF',
    size: 512 * 1024 * 1024 + 1,
    arrayBuffer: () => assert.fail('read oversized RAF'),
  }
  await assert.rejects(collect(developBatch(t, model, [huge], [classic])), /512 MiB/)
  await assert.rejects(collect(developBatch(t, model, [], [classic])), /at least one RAF/)
  await assert.rejects(collect(developBatch(t, model, [photo], [])), /at least one look/)
  await assert.rejects(develop({ ...t, simulated: false }, model, raw, {}), /RAF payload/)
  const broken = raw.slice()
  new DataView(broken.buffer).setUint32(84, 0xffffffff)
  assert.throws(() => checkRaf(broken, model, false), /RAF payload/)
  assert.equal(t.calls.length, 0)
})

test('reject invalid look in any position before starting the batch', async () => {
  const t = camera()
  for (const settings of [{ d192: 21 }, { d185: 0 }, { d199: 0x8007 }, { d19d: 9 }, { d19a: -2 }, null]) {
    await assert.rejects(collect(developBatch(t, model, [photo], [classic, { name: 'bad', settings }])))
  }
  for (const renderTimeoutMs of [Infinity, -1, 0, NaN, 2 ** 32]) {
    await assert.rejects(develop(t, model, raw, {}, { renderTimeoutMs }), /milliseconds/)
  }
  assert.equal(t.calls.length, 0)
})

test('USB mode or profile mismatch blocks uploads or triggers respectively', async () => {
  const wrong = new SimulatedCamera({ mode: 5 })
  await assert.rejects(develop(wrong, model, raw, {}), /USB RAW/)
  assert.deepEqual(wrong.commands, ['get d16e'])
  for (const malformed of [new Uint8Array(625), swiftProfile().subarray(1), Uint8Array.of(29, 0)]) {
    const t = camera((op, [p]) => (op === 0x1015 && p === 0xd185 ? ok(malformed) : undefined))
    await assert.rejects(develop(t, model, raw, {}), /D185 profile/)
    assert.equal(
      t.calls.some((c) => c.op === 0x1016),
      false
    )
  }
})

test('a mode change while the consumer saves a JPEG blocks the next profile write', async () => {
  const sim = new SimulatedCamera()
  const batch = developBatch(sim, model, [photo], [classic, acros])
  await batch.next()
  const i = sim.commands.length
  sim.config.mode = 5
  await assert.rejects(batch.next(), /USB RAW/)
  assert.deepEqual(sim.commands.slice(i), ['get d16e'])
})

test('only a unique, fresh handle is downloaded, even when older renders remain', async () => {
  let polls = 0
  const t = camera((op) => (op === 0x1007 ? ok(++polls > 2 ? list(25, 1) : list(25)) : undefined))
  await develop(t, model, raw, {}, { pollIntervalMs: 1 })
  assert.equal(polls, 3)
  assert.deepEqual(t.calls.at(-1).params, [1])
  for (const bad of [
    new Uint8Array(),
    asWords(1),
    asWords(0, 5),
    list(0),
    list(0xffffffff),
    list(2, 2),
    list(1),
    list(25, 1, 2),
  ]) {
    let reads = 0
    const broken = camera((op) => (op === 0x1007 ? ok(++reads === 1 ? list(25) : bad) : undefined))
    await assert.rejects(develop(broken, model, raw, {}), /object/)
    assert.equal(
      broken.calls.some((c) => c.op === 0x1009),
      false
    )
  }
})

test('busy reads retry, busy writes and missing replies stop without replay', async () => {
  const busy = { code: 0x2019, data: new Uint8Array() }
  let once = true
  const t = camera((op) => {
    if (op === 0x1015 && once) {
      once = false
      return busy
    }
  })
  await develop(t, model, raw, {})
  assert.equal(t.calls.filter((c) => c.params[0] === 0xd16e).length, 3)
  for (const target of [0x900c, 0x900d, 0xd185, 0xd183]) {
    const broken = camera((op, [p]) => ((op === 0x1016 ? p : op) === target ? busy : undefined))
    await assert.rejects(develop(broken, model, raw, {}), /2019/)
    assert.equal(broken.calls.filter((c) => (c.op === 0x1016 ? c.params[0] : c.op) === target).length, 1)
  }
  const lost = camera((op) => (op === 0x900d ? { data: new Uint8Array() } : undefined))
  await assert.rejects(develop(lost, model, raw, {}), /missing response/)
  assert.equal(lost.calls.filter((c) => c.op === 0x900d).length, 1)
})

test('timeout, cancellation and consumer stop prevent subsequent uploads', async () => {
  const stuck = new SimulatedCamera({ stuckRender: true })
  await assert.rejects(
    develop(stuck, model, raw, {}, { renderTimeoutMs: 10, pollIntervalMs: 1000 }),
    (e) => e.name === 'TimeoutError' && /reconnect/.test(e.message)
  )
  assert.equal(stuck.commands.filter((c) => c.startsWith('set d183')).length, 1)
  let later = 0
  const inputs = [
    photo,
    {
      ...photo,
      load: () => {
        later++
        return raw
      },
    },
  ]
  const controller = new AbortController()
  const t = new SimulatedCamera()
  const batch = developBatch(t, model, inputs, [classic, acros], { signal: controller.signal })
  await batch.next()
  controller.abort()
  await assert.rejects(batch.next(), { name: 'AbortError' })
  assert.equal(t.commands.filter((c) => c.startsWith('set d183')).length, 1)
  for await (const result of developBatch(new SimulatedCamera(), model, inputs, [classic])) {
    assert.equal(result.photoIndex, 0)
    break
  }
  assert.equal(later, 0)
})

test('invalid or oversized camera JPEG never reaches the consumer', async () => {
  const camera = new SimulatedCamera({ corruptJpeg: true })
  await assert.rejects(develop(camera, model, raw, {}), /JPEG/)
  const jpeg = await develop(new SimulatedCamera(), model, raw, {})
  const huge = jpeg.slice()
  // SOF0 is the first frame in the simulator's 8x8 grayscale JPEG.
  const frame = Buffer.from(huge).indexOf(Buffer.from([0xff, 0xc0]))
  huge.fill(0xff, frame + 5, frame + 9)
  for (const broken of [huge, jpeg.subarray(0, -2), Uint8Array.of(0xff, 0xd8, 0xff, 0xd9)]) {
    await assert.rejects(checkJpeg(broken, true), /JPEG/)
  }
})
