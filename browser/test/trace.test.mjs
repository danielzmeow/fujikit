import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { SimulatedCamera } from '../dist/simulator.js'
import { supportedFirmware } from '../dist/index.js'

const load = (path) => JSON.parse(readFileSync(new URL('../../' + path, import.meta.url), 'utf8'))
const trace = load('conformance/qualify-usb.trace.json')

test('X100VI firmware gate matches the reviewed Swift evidence catalog', () => {
  const records = load('records/usb-slots-v1.json').verified.filter((r) => r.model === 'X100VI')
  assert.deepEqual(records.map((r) => r.firmware).sort(), supportedFirmware)
  assert.ok(records.every((r) => r.slot_count === 7))
})

// Replay commands produced by Swift, not a separate implementation of qualification.
// All slot bytes must match at every phase, including simulated power cycles.
assert.equal(trace.format, 'fujikit.qualify-usb.conformance.v1')
assert.ok(trace.scenarios.length >= 12)
for (const scenario of trace.scenarios) {
  test('Simulator replays Swift trace / ' + scenario.name, async () => {
    let slots = scenario.initial_slots
    for (const phase of scenario.phases) {
      const io = new SimulatedCamera({ ...scenario.camera, initial_slots: slots })
      for (const [i, line] of phase.commands.entries()) {
        const [op, prop, bytes] = line.split(' ')
        const id = parseInt(prop, 16)
        if (op === 'get') await io.request(0x1015, [id])
        else {
          assert.equal(op, 'set')
          const pending = io.request(0x1016, [id], Buffer.from(bytes, 'hex'))
          if (scenario.camera.disconnect_on_write && i === phase.commands.length - 1) {
            await assert.rejects(pending, /disconnected/)
          } else await pending
        }
      }
      assert.deepEqual(io.commands, phase.commands)
      assert.deepEqual(io.slots, phase.slots_after)
      slots = io.slots
      await io.close()
    }
  })
}
