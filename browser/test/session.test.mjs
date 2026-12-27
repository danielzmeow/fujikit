import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { connectTransport, parseBackup, slotToArchive, archiveToSlot } from '../dist/index.js'
import { SimulatedCamera, simulatedRAF } from '../dist/simulator.js'

const permissions = { allowDevelop: true, allowWrites: true }
const look = { name: 'Tide', settings: { d192: 11, d19d: 20, d19a: 2, d195: 1 } }
const save = { saveBackup: (text) => parseBackup(text).slots.length === 7 }
const content = (io) => io.commands.filter((c) => c.startsWith('set ') && !c.startsWith('set d18c'))
async function setup(options = {}, auth = permissions) {
  const io = new SimulatedCamera(options)
  const camera = await connectTransport(io, auth)
  return { io, camera }
}

test('from browser backup through a v2 archive, write and restore one slot, preserving six others', async () => {
  const { camera, io } = await setup()
  io.selected = 5
  const original = await camera.backup()
  const { archive } = slotToArchive(original.slots[1])
  const { slot } = archiveToSlot(archive, 3)
  let recovery
  const { after } = await camera.writeRecipe(3, slot, {
    saveBackup: async (json) => {
      assert.equal(content(io).length, 0)
      recovery = parseBackup(json)
      return true
    },
  })
  assert.equal(io.selected, 5)
  assert.deepEqual(original, recovery)
  assert.equal(after.slots[2].settings.d192, 11)
  assert.equal(after.slots[2].name, slot.name)
  const restored = await camera.restoreSlot(recovery, 3, save)
  assert.deepEqual(restored.after, original)
  assert.equal(io.selected, 5)
  assert.ok(!io.commands.some((c) => /^set d(18e|18f|1a[345])/.test(c)))
  await camera.close()
  await camera.close()
  await assert.rejects(camera.backup(), /closed/)
})

test('partial looks keep priority, conditional restore recovers dormant color, Kelvin and mono tint', async () => {
  const { camera, io } = await setup()
  io.slots[1].d191 = '0100'
  const before = await camera.backup()
  await camera.writeRecipe(
    1,
    { name: 'Mono', settings: { d192: 12, d193: 40, d194: 20, d199: 0x8007, d19c: 6400 } },
    save
  )
  assert.equal(io.slots[1].d191, '0100')
  assert.equal(io.slots[1].d193, '2800')
  assert.equal(io.slots[1].d19c, '0019')
  const { after } = await camera.restoreSlot(before, 1, save)
  assert.deepEqual(after, before)
  await camera.writeRecipe(3, { name: 'Color', settings: { d192: 4, d19f: 40 } }, save)
  assert.deepEqual((await camera.restoreSlot(before, 3, save)).after, before)
})

test('unknown model or version can only be identified', async () => {
  for (const o of [
    { model: 'X100V' },
    { firmware: '1.33' },
    { firmware: '1.32-dev' },
    { model: 'X100VI II' },
  ]) {
    const { io, camera } = await setup(o)
    assert.equal(camera.info.supported, false)
    assert.throws(() => {
      camera.info.supported = true
    })
    await assert.rejects(camera.backup(), /identification/)
    await assert.rejects(camera.writeRecipe(1, look, save), /firmware/)
    await assert.rejects(camera.develop(simulatedRAF(), {}), /firmware/)
    assert.deepEqual(io.commands, ['1001'])
  }
})

test('default permissions, protection, malformed inputs and invalid model backups fail before I/O', async () => {
  const { camera: a, io: x } = await setup({}, {})
  await assert.rejects(a.writeRecipe(1, look, save), /allowWrites/)
  await assert.rejects(a.develop(simulatedRAF(), {}), /allowDevelop/)
  assert.deepEqual(x.commands, ['1001'])
  const { camera, io } = await setup({}, { ...permissions, protectedSlots: [1] })
  await assert.rejects(camera.writeRecipe(1, look, save), /protected/)
  await assert.rejects(camera.writeRecipe(0, look, save))
  await assert.rejects(camera.writeRecipe(2, look, {}), /saveBackup/)
  for (const settings of [
    { d192: 0 },
    { d192: 21 },
    { d192: 1, d18d: 1 },
    { d192: 1, d1a5: 1 },
    { d192: 1, d19d: 3 },
    { d192: 1, d190: 65535 },
    { d192: 1, d199: 0x8007 },
    { d192: 1, d199: 0x8007, d19c: 1200 },
  ]) {
    await assert.rejects(camera.writeRecipe(2, { name: 'Bad', settings }, save))
  }
  await assert.rejects(camera.restoreSlot({ kind: 'fuji-slots', model: 'X-T5', slots: [] }, 2, save), /model/)
  await assert.rejects(
    camera.restoreSlot({ kind: 'fuji-slots', model: 'X100VI', slots: [{ number: 2, ...look }] }, 2, save),
    /Incomplete/
  )
  assert.deepEqual(io.commands, ['1001'])
})

test('save callback refusal, failures and edits during backup never change slot contents', async () => {
  for (const action of ['reject', 'error', 'changed', 'abort']) {
    const { camera, io } = await setup()
    const controller = new AbortController()
    await assert.rejects(
      camera.writeRecipe(5, look, {
        signal: controller.signal,
        saveBackup: async () => {
          if (action === 'reject') return false
          if (action === 'error') throw new Error('disk full')
          if (action === 'changed') io.slots[5].d192 = '0b00'
          if (action === 'abort') controller.abort()
          return true
        },
      })
    )
    assert.equal(content(io).length, 0)
  }
})

test('wrong mode, missing slots and ignored cursor cannot corrupt content', async () => {
  for (const config of [{ mode: 5 }, { slot_count: 6 }, { ignore_writes: ['d18c'] }]) {
    const { io, camera } = await setup(config)
    await assert.rejects(camera.writeRecipe(2, look, save))
    assert.equal(content(io).length, 0)
  }
})

test('ignored writes, rejected properties and dropped connections leave a fresh usable backup', async () => {
  for (const config of [
    { ignore_writes: ['d19d'] },
    { reject_props: ['d19d'] },
    { disconnect_on_write: 11 },
  ]) {
    const { io, camera } = await setup(config)
    let backup
    await assert.rejects(
      camera.writeRecipe(2, look, {
        saveBackup: (text) => {
          backup = parseBackup(text)
          return true
        },
      }),
      /may have changed/
    )
    assert.equal(backup.slots[1].name, 'Classic Chrome')
    assert.ok(content(io).length > 0)
    if (config.disconnect_on_write) assert.equal(io.commands.filter((c) => c.startsWith('set ')).length, 11)
    const recovered = await setup({ initial_slots: io.slots })
    assert.deepEqual((await recovered.camera.restoreSlot(backup, 2, save)).after, backup)
  }
})

test('readback accepts only equivalent Grain Off representations', async () => {
  for (const value of [6, 7, 2]) {
    const { io, camera } = await setup({ ignore_writes: ['d195'] })
    io.slots[2].d195 = '0' + value + '00'
    if (value === 2) await assert.rejects(camera.writeRecipe(2, look, save), /d195/)
    else await camera.writeRecipe(2, look, save)
  }
})

test('session holds exclusive access through callbacks and suspended batch yields', async () => {
  const { camera, io } = await setup()
  const change = structuredClone(look)
  await camera.writeRecipe(2, change, {
    saveBackup: async () => {
      change.settings.d192 = 3
      await assert.rejects(camera.backup(), /busy/)
      return true
    },
  })
  assert.equal(io.slots[2].d192, '0b00')
  const batch = camera.developBatch([{ name: 'One.RAF', load: simulatedRAF.bind(null, 'X100VI') }], [look])
  const r = await batch.next()
  assert.match(r.value.filename, /REHEARSAL/)
  await assert.rejects(camera.backup(), /busy/)
  await assert.rejects(camera.close(), /busy/)
  await batch.return()
  await camera.backup()
})

test('invalid and truncated identity responses close the session', async () => {
  for (const data of [[], [255], Array(18).fill(255)]) {
    let closed = false
    await assert.rejects(
      connectTransport({
        request: async () => ({ code: 0x2001, data: Uint8Array.from(data) }),
        close: async () => {
          closed = true
        },
      })
    )
    assert.equal(closed, true)
  }
})

test('permissions are captured before awaiting identification', async () => {
  const permissions = { allowWrites: false, allowDevelop: false }
  const io = new SimulatedCamera()
  const pending = connectTransport(io, permissions)
  permissions.allowWrites = permissions.allowDevelop = true
  const camera = await pending
  await assert.rejects(camera.writeRecipe(5, look, save), /disabled/)
  await assert.rejects(camera.develop(simulatedRAF(), {}), /allowDevelop/)
  assert.deepEqual(io.commands, ['1001'])
})

test('mode changes inside save stop all sets including cursor movement', async () => {
  const { io, camera } = await setup()
  let mark
  await assert.rejects(
    camera.writeRecipe(3, look, {
      saveBackup: () => {
        mark = io.commands.length
        io.config.mode = 5
        return true
      },
    }),
    /mode changed/
  )
  assert.ok(io.commands.slice(mark).every((c) => c === 'get d16e'))
})

test('reject ambiguous priority edits and missing dormant words before writes', async () => {
  const { io, camera } = await setup()
  io.slots[1].d191 = '0100'
  const backup = await camera.backup()
  delete backup.slots[0].settings.d19c
  await assert.rejects(camera.restoreSlot(backup, 1, save), /dormant/)
  await assert.rejects(camera.writeRecipe(1, look, save), /locked/)
  assert.equal(content(io).length, 0)
})

// Run the SDK against the shared Swift safety contract. The Swift mid-write fixture
// counts sets after its backup. This client selects all seven slots first.
const contract = JSON.parse(
  readFileSync(new URL('../../conformance/safety-contract.v1.json', import.meta.url))
)
assert.equal(contract.format, 'fujikit.safety-contract.v1')
const cases = contract.scenarios.filter((s) => s.domain === 'usbSlot')
assert.ok(cases.length >= 9)
for (const scenario of cases) {
  test('USB slot contract / ' + scenario.id, async () => {
    const fault = Object.assign({}, ...scenario.faults)
    const config = {}
    if (fault.ignoreWrite) config.ignore_writes = [fault.ignoreWrite.property.toString(16)]
    if (fault.firmware) config.firmware = fault.firmware.major + '.' + fault.firmware.minor
    if (fault.disconnect) config.disconnect_on_write = 7 + fault.disconnect.onSet
    const { camera, io } = await setup(config, { allowWrites: true, protectedSlots: scenario.protectedSlots })
    const original = structuredClone(io.slots)
    const [number] = scenario.placements
    const start = io.commands.length
    let grainVerified = false,
      failed,
      confirmed
    if (fault.readBack) {
      const request = io.request.bind(io)
      io.request = async (...args) => {
        const result = await request(...args)
        if (
          args[0] === 0x1015 &&
          args[1]?.[0] === fault.readBack.property &&
          io.selected === number &&
          content(io).length
        ) {
          grainVerified = true
          result.data = Uint8Array.of(fault.readBack.value, 0)
        }
        return result
      }
    }
    try {
      confirmed = await camera.writeRecipe(number, look, {
        saveBackup: (text) => {
          if (fault.failingSink) throw Error('Unwritable backup')
          return save.saveBackup(text)
        },
      })
    } catch (e) {
      failed = e
    }
    const commands = io.commands.slice(start)
    const sets = commands.filter((c) => c.startsWith('set '))
    const conditions = {
      throwsError: !!failed,
      notConfirmed: !!failed && !confirmed,
      confirmed: !!confirmed && !failed,
      sinkFailed: /Unwritable backup/.test(failed?.message),
      cursorRefused: /did not select/.test(failed?.message),
      noContentWrites: content(io).length === 0,
      unchanged: JSON.stringify(io.slots) === JSON.stringify(original),
      highlightMismatch: /d19d readback mismatch/.test(failed?.message),
      disconnected: /disconnected/.test(failed?.message),
      contentBeforeDisconnect: content(io).length > 1,
      noCommandsAfterDisconnect:
        sets.length === config.disconnect_on_write && commands.at(-1) === sets.at(-1),
      firmwareRefused: /firmware/.test(failed?.message),
      protectedRefused: /protected/.test(failed?.message),
      noCommands: commands.length === 0,
      noSets: sets.length === 0,
      grainVerified,
      grainMismatch: /d195 readback mismatch/.test(failed?.message),
    }
    for (const key of scenario.expectations) assert.equal(conditions[key], true, key)
    await camera.close()
  })
}
