import assert from 'node:assert/strict'
import test from 'node:test'
import { openUSB } from '../dist/usb.js'

const chunk = 512 * 1024
const open = '10000000010002100000000001000000'
const close = (tx) => packet(1, 0x1003, tx).toString('hex')
function packet(type, code, tx, bytes = []) {
  const b = Buffer.alloc(12 + bytes.length)
  b.writeUInt32LE(b.length)
  b.writeUInt16LE(type, 4)
  b.writeUInt16LE(code, 6)
  b.writeUInt32LE(tx, 8)
  b.set(bytes, 12)
  return b
}
const ok = (tx) => packet(3, 0x2001, tx)
const info = () => packet(2, 0x1001, 1, [1, 2, 3])

// No implementation internals. These doubles model the browser, including
// nonzero DataView offsets, an unrelated interface and a non-default config.
function fixture(...responses) {
  const events = [],
    writes = []
  const bulk = (direction, endpointNumber) => ({ direction, endpointNumber, type: 'bulk', packetSize: 512 })
  const alternate = {
    interfaceClass: 6,
    interfaceSubclass: 1,
    interfaceProtocol: 1,
    endpoints: [bulk('out', 5), { type: 'interrupt' }, bulk('in', 2)],
  }
  const intf = { interfaceNumber: 3, claimed: false, alternate }
  const config = { configurationValue: 4, interfaces: [{ alternate: { interfaceClass: 8 } }, intf] }
  const device = {
    vendorId: 0x04cb,
    opened: false,
    configuration: null,
    configurations: [config],
    async open() {
      this.opened = true
      events.push('open')
    },
    async selectConfiguration(n) {
      events.push('config ' + n)
      this.configuration = config
    },
    async claimInterface(n) {
      events.push('claim ' + n)
      intf.claimed = true
    },
    async transferOut(n, data) {
      assert.equal(n, 5)
      writes.push(Buffer.from(data))
      return { status: 'ok', bytesWritten: data.length }
    },
    async transferIn(n, length) {
      assert.equal(n, 2)
      assert.equal(length, chunk)
      assert.ok(responses.length, 'no scripted USB read left')
      const next = responses.shift()
      if (typeof next === 'function') return next()
      const b = Buffer.concat([Buffer.of(0xff), next, Buffer.of(0xfe)])
      return { status: 'ok', data: new DataView(b.buffer, b.byteOffset + 1, next.length) }
    },
    async releaseInterface(n) {
      intf.claimed = false
      events.push('release ' + n)
    },
    async close() {
      this.opened = false
      events.push('close')
    },
  }
  const usb = {
    async requestDevice(opts) {
      events.push('pick')
      assert.deepEqual(opts, { filters: [{ vendorId: 0x04cb }] })
      return device
    },
  }
  return { usb, device, events, writes, alternate, config, hex: () => writes.map((w) => w.toString('hex')) }
}

test('synchronous picker, OpenSession(1) at id 0, fragment reassembly, coalesced reply and owned cleanup', async () => {
  const frame = Buffer.concat([info(), packet(3, 0x2001, 1, [4, 3, 2, 1, 0xff, 0xff, 0xff, 0xff])])
  const f = fixture(ok(0), frame.subarray(0, 4), frame.subarray(4, 13), frame.subarray(13), ok(2))
  f.device.configurations.unshift({
    configurationValue: 1,
    interfaces: [{ alternate: { interfaceClass: 8 } }],
  })
  const opened = openUSB({ usb: f.usb })
  assert.deepEqual(f.events, ['pick'])
  const camera = await opened
  const result = await camera.request(0x1001)
  assert.deepEqual(result, { code: 0x2001, data: Uint8Array.of(1, 2, 3), params: [0x01020304, 0xffffffff] })
  await Promise.all([camera.close(), camera.close()])
  await assert.rejects(camera.request(0x1001), /closed/)
  assert.deepEqual(f.events, ['pick', 'open', 'config 4', 'claim 3', 'release 3', 'close'])
  assert.deepEqual(f.hex(), [open, '0c0000000100011001000000', close(2)])
})

test('configured device, property set/get, body refusal and continued session', async () => {
  const f = fixture(ok(0), packet(3, 0x200a, 1), ok(2), packet(2, 0x1015, 3, [1, 0]), ok(3), ok(4))
  f.device.configuration = f.config
  const controller = new AbortController()
  const camera = await openUSB({ usb: f.usb, signal: controller.signal })
  controller.abort() // opening signal has no effect after connection
  assert.equal((await camera.request(0x1015, [0xd16e])).code, 0x200a)
  const bytes = Uint8Array.of(1, 0)
  const writing = camera.request(0x1016, [0xd18c], bytes)
  bytes[0] = 7
  assert.equal((await writing).code, 0x2001)
  assert.deepEqual((await camera.request(0x1015, [0xd18c])).data, Uint8Array.of(1, 0))
  await camera.close()
  assert.equal(f.events.includes('config 4'), false)
  assert.deepEqual(f.hex(), [
    open,
    '1000000001001510010000006ed10000',
    '1000000001001610020000008cd10000',
    '0e00000002001610020000000100',
    '1000000001001510030000008cd10000',
    close(4),
  ])
})

test('large RAF upload and image download use packet-aligned chunks and tolerate a zero-length delimiter', async () => {
  const image = packet(2, 0x1009, 3, Buffer.alloc(2 * chunk - 12, 23))
  const f = fixture(
    ok(0),
    ok(1),
    ok(2),
    image.subarray(0, chunk),
    image.subarray(chunk),
    Buffer.alloc(0),
    ok(3),
    ok(4)
  )
  const camera = await openUSB({ usb: f.usb })
  await camera.request(0x900c, [0, 0, 0], new Uint8Array(82))
  const bytes = Buffer.alloc(chunk + 512 - 12, 57)
  await camera.request(0x900d, [], bytes)
  assert.deepEqual(
    f.writes.slice(4).map((b) => b.length),
    [chunk, 512, 0]
  )
  assert.deepEqual(Buffer.concat(f.writes.slice(4)), packet(2, 0x900d, 2, bytes))
  const result = await camera.request(0x1009, [0x90000003])
  assert.deepEqual(Buffer.from(result.data), image.subarray(12))
  await camera.close()
})

test('reject invalid parameters, wrong data direction, foreign sessions and deletes before sending anything', async () => {
  const f = fixture(ok(0), ok(1))
  const camera = await openUSB({ usb: f.usb })
  for (const args of [
    [0x1002, [1]],
    [0x1003],
    [0x100b, [1]],
    [0x1015, [-1]],
    [0x1015, [2 ** 32]],
    [0x1015, [NaN]],
    [0x1015, [1.1]],
    [0x1015, [,]],
    [0x1001, [], Uint8Array.of(1)],
    [0x1016, [0xd18c]],
    [0x1016, [0xd16e], Uint8Array.of(6, 0)],
    [0x1016, [0xd18f], Uint8Array.of(1, 0)],
    [0x1016, [0xd185], Uint8Array.of(1, 0)],
    [0x1016, [0xd18d], Uint8Array.of(25, 0)],
    [0x1016, [0xd18c], new Uint8Array(1024 * 1024 + 1)],
    [0x900d, [], new Uint8Array()],
  ]) {
    await assert.rejects(camera.request(...args), RangeError)
  }
  await assert.rejects(camera.request(0x1001, [], undefined, AbortSignal.abort()), { name: 'AbortError' })
  await camera.close()
  assert.deepEqual(f.hex(), [open, close(1)])
})

test('invalid options and pre-aborted connection do not show a picker', async () => {
  const f = fixture()
  for (const timeoutMs of [0, -1, 0.1, Infinity, 120001]) {
    await assert.rejects(openUSB({ usb: f.usb, timeoutMs }), RangeError)
  }
  await assert.rejects(openUSB({ usb: f.usb, signal: AbortSignal.abort() }), { name: 'AbortError' })
  assert.deepEqual(f.events, [])
})

test('refuse other USB devices, ambiguous interfaces, malformed endpoints and existing claims', async () => {
  for (const edit of [
    (f) => {
      f.device.vendorId = 0x1234
    },
    (f) => {
      f.device.opened = true
    },
    (f) => {
      f.alternate.interfaceClass = 8
    },
    (f) => {
      f.config.interfaces.push(f.config.interfaces[1])
    },
    (f) => {
      f.alternate.endpoints[0].direction = 'in'
    },
    (f) => {
      f.alternate.endpoints[0].packetSize = 511
    },
    (f) => {
      f.alternate.endpoints[0].endpointNumber = 0
    },
    (f) => {
      f.config.interfaces[1].claimed = true
    },
    (f) => {
      f.device.claimInterface = async () => {
        throw new Error('busy')
      }
    },
  ]) {
    const f = fixture()
    edit(f)
    await assert.rejects(openUSB({ usb: f.usb }), /Fujifilm|in use|interface|endpoint|claim/)
    assert.equal(f.writes.length, 0)
    assert.equal(f.events.includes('release 3'), false)
    assert.equal(f.events.includes('open'), f.events.includes('close'))
  }
})

test('refuse an existing PTP session without sending CloseSession or retrying', async () => {
  const f = fixture(packet(3, 0x201e, 0))
  await assert.rejects(openUSB({ usb: f.usb }), /already open/)
  assert.deepEqual(f.hex(), [open])
  assert.deepEqual(f.events.slice(-2), ['release 3', 'close'])
})

test('malformed, ambiguous or oversized replies invalidate the session with no further PTP traffic', async () => {
  const huge = info()
  huge.writeUInt32LE(0xffffffff)
  const short = info()
  short.writeUInt32LE(11)
  for (const replies of [
    [huge],
    [short],
    [ok(1)],
    [ok(2)],
    [packet(4, 0x4001, 1)],
    [packet(2, 0x1015, 1)],
    [info(), info()],
    [info(), packet(3, 0x200a, 1)],
    [packet(3, 0x200a, 1, [0])],
    [packet(3, 0x200a, 1, new Uint8Array(24))],
    [Buffer.concat([info(), ok(1), ok(1)])],
    [packet(3, 0x1001, 1)],
    [Buffer.alloc(0), Buffer.alloc(0)],
    [() => ({ status: 'stall' })],
  ]) {
    const f = fixture(ok(0), ...replies)
    const camera = await openUSB({ usb: f.usb })
    await assert.rejects(camera.request(0x1001), /PTP|USB/)
    await assert.rejects(camera.request(0x1001), /closed/)
    await camera.close()
    assert.equal(f.writes.length, 2)
    assert.deepEqual(f.events.slice(-2), ['release 3', 'close'])
  }
})

test('short write and disconnect stop immediately, never replay a transfer', async () => {
  for (const result of [
    async () => ({ status: 'ok', bytesWritten: 1 }),
    async () => {
      throw new Error('unplugged')
    },
  ]) {
    const f = fixture(ok(0))
    const camera = await openUSB({ usb: f.usb })
    let count = 0
    f.device.transferOut = () => {
      count++
      return result()
    }
    await assert.rejects(camera.request(0x1016, [0xd18c], Uint8Array.of(1, 0)), /write|unplugged/)
    await camera.close()
    assert.equal(count, 1)
    assert.equal(f.device.opened, false)
  }
})

test('concurrent calls fail fast and close waits for the current transaction', async () => {
  const f = fixture(ok(0), info(), ok(1), ok(2))
  const camera = await openUSB({ usb: f.usb })
  const read = camera.request(0x1001)
  await assert.rejects(camera.request(0x1001), /in progress/)
  const closing = camera.close()
  await assert.rejects(camera.request(0x1001), /closed/)
  await Promise.all([read, closing])
  assert.deepEqual(f.hex(), [open, '0c0000000100011001000000', close(2)])
})

test('close while a read is cancelled or times out never sends a second command', async () => {
  for (const cancel of [true, false]) {
    const controller = new AbortController()
    const f = fixture(ok(0), () => {
      if (cancel) controller.abort()
      return new Promise(() => {})
    })
    const camera = await openUSB({ usb: f.usb, timeoutMs: 25 })
    const read = camera.request(0x1001, [], undefined, controller.signal)
    const closing = camera.close()
    await assert.rejects(read, { name: cancel ? 'AbortError' : 'TimeoutError' })
    await closing
    assert.equal(f.writes.length, 2)
    assert.deepEqual(f.events.slice(-2), ['release 3', 'close'])
  }
})

test('a lost session is terminal and cleanup always attempts device close', async () => {
  const f = fixture(ok(0), packet(3, 0x2003, 1))
  const camera = await openUSB({ usb: f.usb })
  f.device.releaseInterface = async () => {
    throw new Error('unplugged')
  }
  assert.equal((await camera.request(0x1001)).code, 0x2003)
  await assert.rejects(camera.request(0x1001), /closed/)
  assert.equal(f.writes.length, 2)
  assert.equal(f.events.at(-1), 'close')
})

test('aborted setup releases an eventual late device open without claiming the interface', async () => {
  const f = fixture()
  const controller = new AbortController()
  let resume
  f.device.open = async () => {
    controller.abort()
    await new Promise((resolve) => {
      resume = resolve
    })
    f.device.opened = true
  }
  await assert.rejects(openUSB({ usb: f.usb, timeoutMs: 25, signal: controller.signal }), {
    name: 'AbortError',
  })
  await assert.rejects(openUSB({ usb: f.usb }), /in use/)
  resume()
  await new Promise((resolve) => setImmediate(resolve))
  assert.deepEqual(f.events, ['pick', 'pick', 'close'])
})
