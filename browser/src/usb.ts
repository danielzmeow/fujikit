import type { Response, Transport } from './protocol.js'
import { virtualDevices } from './usb-brand.js'

// Structural WebUSB subset. Consumers don't need global WebUSB type declarations.
interface Endpoint {
  readonly endpointNumber: number
  readonly direction: string
  readonly type: string
  readonly packetSize: number
}
interface Configuration {
  readonly configurationValue: number
  readonly interfaces: readonly {
    readonly interfaceNumber: number
    readonly claimed: boolean
    readonly alternate: {
      readonly interfaceClass: number
      readonly interfaceSubclass: number
      readonly interfaceProtocol: number
      readonly endpoints: readonly Endpoint[]
    }
  }[]
}
interface Device {
  readonly vendorId: number
  readonly opened: boolean
  readonly configuration: Configuration | null
  readonly configurations: readonly Configuration[]
  open(): Promise<void>
  selectConfiguration(value: number): Promise<void>
  claimInterface(id: number): Promise<void>
  releaseInterface(id: number): Promise<void>
  transferOut(id: number, data: Uint8Array<ArrayBuffer>): Promise<{ status: string; bytesWritten: number }>
  transferIn(id: number, length: number): Promise<{ status: string; data?: DataView | null }>
  close(): Promise<void>
}
interface Picker {
  requestDevice(options: { filters: { vendorId: number }[] }): Promise<Device>
}
export interface USBOptions {
  /** Optional WebUSB provider, for example a test double. Defaults to navigator.usb. */
  usb?: Picker
  /** Applies to opening only. Pass a separate signal with each cancellable operation. */
  signal?: AbortSignal
  /** Per USB operation in milliseconds (default 5000). A transaction can take up to two minutes. */
  timeoutMs?: number
}

const FUJI = 0x04cb,
  OPEN = 0x1002,
  CLOSE = 0x1003,
  OK = 0x2001
const MiB = 1024 * 1024,
  CHUNK = 512 * 1024,
  HEADER = 12
const owners = new WeakSet<Device>()

// See docs/FUJIFILM-PROTOCOL.md §2.1 and the AndroidStarter transport. Never
// select a mass storage, video, or arbitrary vendor interface on the same body.
function ptpInterfaces(config: Configuration) {
  return config.interfaces.filter(
    ({ alternate: a }) => a.interfaceClass === 6 && a.interfaceSubclass === 1 && a.interfaceProtocol === 1
  )
}
function ports(config: Configuration) {
  const candidates = ptpInterfaces(config)
  const intf = candidates[0]
  if (
    candidates.length !== 1 ||
    intf.claimed ||
    !Number.isInteger(intf.interfaceNumber) ||
    intf.interfaceNumber < 0 ||
    intf.interfaceNumber > 255
  ) {
    throw new Error('Expected one available USB PTP interface. Select USB RAW CONV./BACKUP RESTORE.')
  }
  const bulk = intf.alternate.endpoints.filter((e) => e.type === 'bulk')
  const input = bulk.find((e) => e.direction === 'in')
  const output = bulk.find((e) => e.direction === 'out')
  if (
    bulk.length !== 2 ||
    !input ||
    !output ||
    bulk.some(
      (e) =>
        !Number.isInteger(e.endpointNumber) ||
        e.endpointNumber < 1 ||
        e.endpointNumber > 15 ||
        ![8, 16, 32, 64, 512, 1024].includes(e.packetSize)
    )
  ) {
    throw new Error('Invalid PTP bulk endpoints.')
  }
  return { id: intf.interfaceNumber, input, output }
}

// WebUSB does not accept AbortSignal. Once an in-flight transfer times out
// or is cancelled, its result cannot safely be consumed by a later request.
async function bounded<T>(action: () => Promise<T>, ms: number, signal?: AbortSignal): Promise<T> {
  signal?.throwIfAborted()
  const timeout = () => new DOMException('Camera USB operation timed out.', 'TimeoutError')
  if (ms <= 0) throw timeout()
  return new Promise<T>((resolve, reject) => {
    const abort = () => finish(() => reject(signal?.reason))
    const timer = setTimeout(() => finish(() => reject(timeout())), ms)
    function finish(complete: () => void) {
      clearTimeout(timer)
      signal?.removeEventListener('abort', abort)
      complete()
    }
    signal?.addEventListener('abort', abort, { once: true })
    try {
      action().then(
        (v) => finish(() => resolve(v)),
        (e) => finish(() => reject(e))
      )
    } catch (e) {
      finish(() => reject(e))
    }
  })
}

/** Request a Fujifilm camera within a user gesture. No automatic reconnection, takeover or retries. */
export async function openUSB(options: USBOptions = {}): Promise<Transport> {
  const { signal, timeoutMs = 5000 } = options
  const usb = options.usb ?? (globalThis.navigator as { usb?: Picker } | undefined)?.usb
  if (!usb) throw new Error('WebUSB is unavailable. Use a compatible browser over HTTPS or localhost.')
  if (!Number.isInteger(timeoutMs) || timeoutMs <= 0 || timeoutMs > 120_000) {
    throw new RangeError('USB timeoutMs must be an integer from 1 to 120000.')
  }
  const device = await bounded(() => usb.requestDevice({ filters: [{ vendorId: FUJI }] }), 120_000, signal)
  signal?.throwIfAborted()
  if (device.vendorId !== FUJI) throw new Error('Expected a Fujifilm USB device.')
  if (device.opened || owners.has(device)) throw new Error('USB device already in use.')
  owners.add(device)
  let claimed: number | undefined
  let pending: Promise<void> | undefined
  const step = (action: () => Promise<void>) => bounded(() => (pending = action()), timeoutMs, signal)
  async function release() {
    // A cancelled open/claim may complete late. Keep ownership until it settles.
    await pending?.catch(() => {})
    try {
      if (claimed !== undefined && device.opened) {
        await bounded(() => device.releaseInterface(claimed!), timeoutMs)
      }
    } finally {
      try {
        if (device.opened) await device.close()
      } finally {
        owners.delete(device)
      }
    }
  }
  const dispose = () => bounded(release, timeoutMs)
  try {
    await step(() => device.open())
    if (!device.configuration) {
      const candidates = device.configurations.filter((c) => ptpInterfaces(c).length > 0)
      if (candidates.length !== 1) throw new Error('Expected one USB configuration with a PTP interface.')
      const config = candidates[0]
      await step(() => device.selectConfiguration(config.configurationValue))
    }
    const config = device.configuration
    if (!config) throw new Error('Camera configuration was not selected.')
    const io = ports(config)
    try {
      await step(async () => {
        await device.claimInterface(io.id)
        claimed = io.id
      })
    } catch (cause) {
      if (signal?.aborted || (cause instanceof DOMException && cause.name === 'TimeoutError')) throw cause
      throw new Error('Cannot claim camera. Close other camera apps, reconnect and try again.', { cause })
    }
    const session = new Session(device, io, timeoutMs, dispose)
    await session.open(signal)
    return session
  } catch (e) {
    await dispose().catch(() => {})
    throw e
  }
}

function frame(type: number, code: number, transaction: number, size: number) {
  const bytes = new Uint8Array(HEADER + size)
  const view = new DataView(bytes.buffer)
  view.setUint32(0, bytes.length, true)
  view.setUint16(4, type, true)
  view.setUint16(6, code, true)
  view.setUint32(8, transaction, true)
  return { bytes, view }
}

// Only operations used by the browser SDK. In particular, no DeleteObject,
// whole-camera settings upload, firmware commands, or caller-managed sessions.
const paramCounts = new Map([
  [0x1001, 0],
  [0x1007, 3],
  [0x1009, 1],
  [0x1015, 1],
  [0x1016, 1],
  [0x900c, 3],
  [0x900d, 0],
])
function validate(op: number, params: readonly number[], data?: Uint8Array) {
  if (
    !Array.isArray(params) ||
    params.length !== paramCounts.get(op) ||
    [...params].some((p) => !Number.isInteger(p) || p < 0 || p > 0xffffffff)
  ) {
    throw new RangeError('Invalid PTP operation or parameters.')
  }
  const write = op === 0x1016 || op === 0x900c || op === 0x900d
  if (
    write
      ? !(data instanceof Uint8Array) || !data.length || data.length > (op === 0x900d ? 512 * MiB : MiB)
      : data !== undefined
  )
    throw new RangeError('Invalid PTP data phase or size.')
  if (op === 0x1016 && data) {
    // The transport cannot set unrelated camera settings, even if a caller
    // accidentally forwards an arbitrary property word from an archive.
    const p = params[0]
    const allowed =
      (p === 0xd185 && data.length === 625) ||
      (p === 0xd18d && data.length === 1 + data[0] * 2 && data[0] <= 26) ||
      (data.length === 2 && (p === 0xd183 || p === 0xd18c || (p >= 0xd190 && p <= 0xd1a2)))
    if (!allowed) throw new RangeError('Unsupported PTP property write.')
  }
}

class Session implements Transport {
  readonly simulated: boolean
  private next = 0
  private active?: Promise<Response>
  private closing?: Promise<void>
  private lost = false

  constructor(
    private device: Device,
    private io: ReturnType<typeof ports>,
    private timeoutMs: number,
    private dispose: () => Promise<void>
  ) {
    this.simulated = virtualDevices.has(device)
  }

  async open(signal?: AbortSignal) {
    const { code } = await this.exchange(OPEN, [1], undefined, signal)
    if (code === 0x201e)
      throw new Error('Camera session already open. Close other apps and power cycle the camera.')
    if (code !== OK) throw new Error(`PTP OpenSession returned 0x${code.toString(16)}.`)
  }

  async request(op: number, params: readonly number[] = [], data?: Uint8Array, signal?: AbortSignal) {
    if (this.closing || this.lost) throw new Error('USB session closed. Reconnect the camera.')
    if (this.active) throw new Error('Another USB request is in progress.')
    signal?.throwIfAborted()
    validate(op, params, data)
    try {
      this.active = this.exchange(op, params, data, signal)
      const result = await this.active
      if ([0x2003, 0x2004, 0x2007].includes(result.code)) this.lost = true
      return result
    } catch (e) {
      this.lost = true
      throw e
    } finally {
      this.active = undefined
      if (this.lost) await this.close().catch(() => {})
    }
  }

  close(): Promise<void> {
    return (this.closing ??= this.finish())
  }

  private async finish() {
    // Never interleave CloseSession with an active command. A pending exchange
    // settles independently of request(), which may itself await this cleanup.
    await this.active?.catch(() => {})
    try {
      if (!this.lost && this.device.opened) {
        const { code } = await this.exchange(CLOSE, [])
        if (code !== OK) throw new Error(`PTP CloseSession returned 0x${code.toString(16)}.`)
      }
    } finally {
      await this.dispose()
    }
  }

  private async exchange(
    op: number,
    params: readonly number[],
    data?: Uint8Array,
    signal?: AbortSignal
  ): Promise<Response> {
    if (!this.device.opened || this.next > 0xffffffff) throw new Error('Reconnect the camera.')
    const tx = this.next++
    const deadline = performance.now() + 120_000
    const run = <T>(action: () => Promise<T>) =>
      bounded(action, Math.min(this.timeoutMs, deadline - performance.now()), signal)
    const send = async (bytes: Uint8Array<ArrayBuffer>) => {
      const out = await run(() => this.device.transferOut(this.io.output.endpointNumber, bytes))
      if (out.status !== 'ok' || out.bytesWritten !== bytes.length) throw new Error('Incomplete USB write.')
    }
    const cmd = frame(1, op, tx, params.length * 4)
    params.forEach((p, i) => cmd.view.setUint32(HEADER + i * 4, p, true))
    // Snapshot mutable buffers before the first await. Non-final chunks end
    // on whole USB packets. A packet-aligned data phase needs a delimiter.
    const outgoing = data && frame(2, op, tx, data.length).bytes
    if (outgoing && data) outgoing.set(data, HEADER)
    await send(cmd.bytes)
    if (outgoing) {
      for (let i = 0; i < outgoing.length; i += CHUNK) await send(outgoing.subarray(i, i + CHUNK))
      if (outgoing.length % this.io.output.packetSize === 0) await send(new Uint8Array())
    }

    // A bulk read may split a header or include both DATA and RESPONSE.
    // Request packet-aligned sizes and copy each payload byte just once.
    let bytes: Uint8Array = new Uint8Array(),
      offset = 0
    const take = async (count: number) => {
      const result = new Uint8Array(count)
      let empty = false
      for (let filled = 0; filled < count; ) {
        if (offset === bytes.length) {
          const input = await run(() => this.device.transferIn(this.io.input.endpointNumber, CHUNK))
          const v = input.data
          if (input.status !== 'ok' || !v || v.byteLength > CHUNK) throw new Error('Failed USB read.')
          if (!v.byteLength) {
            if (empty) throw new Error('Stalled USB read.')
            empty = true
            continue
          }
          empty = false
          bytes = new Uint8Array(v.buffer, v.byteOffset, v.byteLength)
          offset = 0
        }
        const n = Math.min(count - filled, bytes.length - offset)
        result.set(bytes.subarray(offset, offset + n), filled)
        offset += n
        filled += n
      }
      return result
    }

    let incoming: Uint8Array | undefined
    const read = op !== OPEN && op !== CLOSE && !outgoing
    for (;;) {
      const h = new DataView((await take(HEADER)).buffer)
      const size = h.getUint32(0, true) - HEADER
      const type = h.getUint16(4, true),
        code = h.getUint16(6, true)
      if (h.getUint32(8, true) !== tx || size < 0) throw new Error('Invalid PTP transaction or length.')
      if (type === 2) {
        if (!read || incoming || code !== op || size > (op === 0x1009 ? 256 * MiB : MiB)) {
          throw new Error('Unexpected PTP data container or size.')
        }
        incoming = await take(size)
        continue
      }
      if (type !== 3 || ![2, 10].includes(code >>> 12) || size > 20 || size % 4) {
        throw new Error('Malformed PTP response.')
      }
      const values = new DataView((await take(size)).buffer)
      if (offset !== bytes.length || (read && (code === OK) !== !!incoming)) {
        throw new Error('Unexpected trailing bytes or conflicting PTP data.')
      }
      const response = Array.from({ length: size / 4 }, (_, i) => values.getUint32(i * 4, true))
      return { code, data: incoming ?? new Uint8Array(), params: response }
    }
  }
}
