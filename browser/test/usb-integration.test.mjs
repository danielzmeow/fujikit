import assert from 'node:assert/strict'
import test from 'node:test'
import { connect, parseBackup } from '../dist/index.js'
import { SimulatedCamera, simulatedRAF, simulatedUSB } from '../dist/simulator.js'

const paper = { name: 'Paper', settings: { d192: 11 } }

// Exercise the physical session branch with a plain USB double. Both layers
// are in memory. Nothing falls back to the host's USB devices.
function physicalDouble(t, body) {
  const provider = simulatedUSB(body)
  const timers = []
  const original = globalThis.setTimeout
  t.mock.method(globalThis, 'setTimeout', (callback, ms, ...args) => {
    if (![20, 100, 300].includes(ms)) return original(callback, ms, ...args)
    timers.push(ms)
    return queueMicrotask(callback)
  })
  const usb = {
    async requestDevice(options) {
      const device = await provider.requestDevice(options)
      return {
        get opened() {
          return device.opened
        },
        get configuration() {
          return device.configuration
        },
        configurations: device.configurations,
        vendorId: device.vendorId,
        // An untrusted adapter cannot enable synthetic uploads with a flag.
        simulated: true,
        ...Object.fromEntries(
          [
            'open',
            'selectConfiguration',
            'claimInterface',
            'releaseInterface',
            'transferIn',
            'transferOut',
            'close',
          ].map((name) => [name, device[name].bind(device)])
        ),
      }
    },
  }
  return { usb, timers }
}

test('WebUSB session through PTP framing, physical guards, backup, verified C3 write and restore', async (t) => {
  const body = new SimulatedCamera()
  body.selected = 5
  const { usb, timers } = physicalDouble(t, body)
  const camera = await connect({ usb, allowWrites: true, allowDevelop: true })
  assert.equal(camera.info.simulated, false)
  assert.equal(camera.info.model, 'X100VI')
  await assert.rejects(camera.develop(simulatedRAF(), paper.settings), /truncated|payload/)
  assert.equal(body.commands.includes('900c'), false)
  const before = await camera.backup()
  assert.equal(before.slots.length, 7)
  assert.equal(body.selected, 5)
  let saved
  const result = await camera.writeRecipe(3, paper, {
    saveBackup: (json) => {
      assert.ok(!body.commands.some((c) => c.startsWith('set d18d')))
      saved = parseBackup(json)
      return true
    },
  })
  assert.deepEqual(saved, before)
  assert.deepEqual(result.before, before)
  assert.equal(result.after.slots[2].name, 'Paper')
  assert.equal(result.after.slots[2].settings.d192, 11)
  assert.deepEqual(await camera.backup(), result.after)
  const restored = await camera.restoreSlot(saved, 3, { saveBackup: () => true })
  assert.deepEqual(restored.after, before)
  assert.equal(body.selected, 5)
  assert.ok(timers.includes(100) && timers.includes(20))
  await camera.close()
  await assert.rejects(camera.backup(), /closed/)
})

test('WebUSB refuses failed slot selection before changing the name or recipe', async (t) => {
  const body = new SimulatedCamera({ ignore_writes: ['d18c'] })
  const { usb } = physicalDouble(t, body)
  const camera = await connect({ usb, allowWrites: true })
  await assert.rejects(camera.writeRecipe(3, paper, { saveBackup: () => true }), /select C2/)
  assert.ok(body.commands.filter((c) => c.startsWith('set ')).every((c) => c.startsWith('set d18c')))
  await camera.close()
})

test('virtual WebUSB always labels simulated output and supports multi-chunk upload', async () => {
  const body = new SimulatedCamera()
  const usb = simulatedUSB(body)
  await assert.rejects(usb.requestDevice({ filters: [{ vendorId: 0x1234 }] }), { name: 'NotFoundError' })
  const camera = await connect({ usb, allowDevelop: true })
  assert.equal(camera.info.simulated, true)
  const bytes = new Uint8Array(600_000)
  bytes.set(simulatedRAF())
  const files = []
  for await (const shot of camera.developBatch([{ name: 'Demo.RAF', load: () => bytes }], [paper, paper])) {
    assert.match(shot.filename, /REHEARSAL/)
    files.push(shot.filename)
  }
  assert.equal(new Set(files).size, 2)
  assert.equal(body.commands.filter((c) => c === '900d').length, 1)
  await camera.close()
})

test('USB disconnection propagates the device event and invalidates the session', async () => {
  const body = new SimulatedCamera({ disconnect_on_write: 1 })
  const usb = simulatedUSB(body)
  let unplugged
  usb.addEventListener('disconnect', (event) => {
    unplugged = event.device
  })
  const camera = await connect({ usb })
  await assert.rejects(camera.backup(), /disconnected/)
  assert.equal(unplugged.opened, false)
  await assert.rejects(camera.backup(), /closed/)
  await camera.close()
})
