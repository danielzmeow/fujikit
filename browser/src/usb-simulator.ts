import type { SimulatedCamera } from './simulator.js'
import { virtualDevices } from './usb-brand.js'

// Exercise an application's own WebUSB client, including its PTP framing.
// There is intentionally no reference to navigator, USB hardware or real I/O.
const vendorId = 0x04cb
const endpoints = [
  { endpointNumber: 1, direction: 'in', type: 'bulk', packetSize: 512 },
  { endpointNumber: 2, direction: 'out', type: 'bulk', packetSize: 512 },
] as const

function reply(type: number, code: number, tx: number, body?: Uint8Array) {
  const out = new Uint8Array(12 + (body?.length ?? 0))
  const view = new DataView(out.buffer)
  view.setUint32(0, out.length, true)
  view.setUint16(4, type, true)
  view.setUint16(6, code, true)
  view.setUint32(8, tx, true)
  if (body) out.set(body, 12)
  return out
}

class VirtualDevice {
  readonly vendorId = vendorId
  readonly productName = 'FujiKit simulated camera'
  readonly configurations = [
    {
      configurationValue: 1,
      interfaces: [
        {
          interfaceNumber: 0,
          claimed: false,
          alternate: {
            interfaceClass: 6,
            interfaceSubclass: 1,
            interfaceProtocol: 1,
            endpoints,
          },
        },
      ],
    },
  ]
  configuration: VirtualDevice['configurations'][number] | null = null
  opened = false
  #next = 0
  #write?: { op: number; tx: number; params: number[] }
  #packet = new Uint8Array(12)
  #offset = 0
  #responses: Uint8Array<ArrayBuffer>[] = []

  constructor(
    private camera: SimulatedCamera,
    private detach: () => void
  ) {}

  async open() {
    this.opened = true
  }
  async selectConfiguration(value: number) {
    if (!this.opened || value !== 1) throw new Error('Invalid simulated USB configuration')
    this.configuration = this.configurations[0]
  }
  async claimInterface(id: number) {
    if (!this.opened || !this.configuration || id !== 0) throw new Error('No simulated USB interface')
    this.configuration.interfaces[0].claimed = true
  }
  async releaseInterface(id: number) {
    if (!this.configuration || id !== 0) throw new Error('No simulated USB interface')
    this.configuration.interfaces[0].claimed = false
  }
  async close() {
    this.opened = false
    if (this.configuration) await this.releaseInterface(0)
    this.configuration = null
    this.#next = this.#offset = 0
    this.#write = undefined
    this.#packet = new Uint8Array(12)
    this.#responses = []
  }

  #check(endpoint: number, expected: number) {
    if (!this.opened || !this.configuration?.interfaces[0].claimed || endpoint !== expected) {
      throw new Error('Simulated USB endpoint unavailable')
    }
  }
  async transferIn(endpoint: number, length: number) {
    this.#check(endpoint, 1)
    const frame = this.#responses[0]
    if (!frame || !Number.isInteger(length) || length < 1) throw new Error('Unexpected simulated USB read')
    const n = Math.min(length, frame.length)
    if (n === frame.length) this.#responses.shift()
    else this.#responses[0] = frame.subarray(n)
    return { status: 'ok' as const, data: new DataView(frame.buffer, frame.byteOffset, n) }
  }

  async transferOut(endpoint: number, bytes: Uint8Array) {
    this.#check(endpoint, 2)
    if (bytes.length && this.#responses.length) throw new Error('Read the previous PTP response first')
    let start = 0
    while (start < bytes.length) {
      const n = Math.min(this.#packet.length - this.#offset, bytes.length - start)
      this.#packet.set(bytes.subarray(start, start + n), this.#offset)
      start += n
      this.#offset += n
      if (this.#offset !== this.#packet.length) continue
      const view = new DataView(this.#packet.buffer)
      const size = view.getUint32(0, true)
      const type = view.getUint16(4, true)
      const op = view.getUint16(6, true)
      const tx = view.getUint32(8, true)
      const limit = type === 1 ? 20 : (op === 0x900d ? 512 : 1) * 1024 * 1024
      if (
        size < 12 ||
        size > 12 + limit ||
        (type === 1 && size % 4) ||
        (this.#write ? type !== 2 || op !== this.#write.op || tx !== this.#write.tx : type !== 1)
      ) {
        throw new Error('Malformed simulated PTP command or data')
      }
      if (size > this.#offset) {
        const packet = new Uint8Array(size)
        packet.set(this.#packet)
        this.#packet = packet
        continue
      }
      this.#packet = new Uint8Array(12)
      this.#offset = 0
      await this.#process(view, op, tx)
    }
    return { status: 'ok' as const, bytesWritten: bytes.length }
  }

  async #process(view: DataView, op: number, tx: number) {
    const respond = (code: number) => this.#responses.push(reply(3, code, tx))
    const pending = this.#write
    this.#write = undefined
    const params =
      pending?.params ??
      Array.from({ length: (view.byteLength - 12) / 4 }, (_, i) => view.getUint32(12 + 4 * i, true))
    if (op === 0x1002) {
      if (this.#next) return respond(0x201e)
      if (tx !== 0 || params.length !== 1 || !params[0]) return respond(0x2006)
      this.#next = 1
      return respond(0x2001)
    }
    if (!this.#next) return respond(0x2003)
    if (tx !== this.#next) return respond(0x2004)
    if (!pending && [0x1016, 0x900c, 0x900d].includes(op)) {
      this.#write = { op, tx, params }
      return
    }
    this.#next++
    if (op === 0x1003) {
      this.#next = 0
      return respond(0x2001)
    }
    try {
      const { code, data } = await this.camera.request(op, params, pending && new Uint8Array(view.buffer, 12))
      if (data.length) this.#responses.push(reply(2, op, tx, data))
      respond(code)
    } catch (e) {
      await this.close()
      this.detach()
      throw e
    }
  }
}

class VirtualUSB extends EventTarget {
  #device: VirtualDevice
  constructor(camera: SimulatedCamera) {
    super()
    if (camera?.simulated !== true) throw new TypeError('Pass a SimulatedCamera')
    this.#device = new VirtualDevice(camera, () => {
      this.dispatchEvent(Object.assign(new Event('disconnect'), { device: this.#device }))
    })
    virtualDevices.add(this.#device)
  }
  async requestDevice({ filters }: { readonly filters: readonly { readonly vendorId?: number }[] }) {
    if (!filters.some((f) => f.vendorId === vendorId)) {
      throw new DOMException('No matching simulated camera', 'NotFoundError')
    }
    return this.#device
  }
}

/** Inject this into a WebUSB client instead of navigator.usb. Only the PTP bulk subset is modeled. */
export function simulatedUSB(camera: SimulatedCamera) {
  return new VirtualUSB(camera)
}
