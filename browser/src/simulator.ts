import { encodeString, isMono, u16, word } from './protocol.js'
import type { Backup, Response, Transport } from './protocol.js'

/** Raw slot properties in the same little-endian hex format as qualify-usb.trace.json. */
export type SlotBytes = Record<string, Record<string, string>>
export interface Simulation {
  model?: string
  firmware?: string
  mode?: number
  /** Use an existing backup or the bytes from a conformance fixture. */
  backup?: Backup
  initial_slots?: SlotBytes
  slot_count?: number
  ignore_writes?: readonly string[]
  reject_props?: readonly string[]
  reject_values?: Readonly<Record<string, readonly string[]>>
  disconnect_on_write?: number
  reject_color_in_monochrome?: boolean
  empty_name_is_one_null?: boolean
  stuckRender?: boolean
  corruptJpeg?: boolean
}

const hex = (b: Uint8Array) => Array.from(b, (v) => v.toString(16).padStart(2, '0')).join('')
const unhex = (s: string) => Uint8Array.from(s.match(/../g) ?? [], (p) => parseInt(p, 16))
const u32 = (n: number) => [...u16(n), ...u16(n >>> 16)]
const response = (code: number, data = new Uint8Array() as Uint8Array): Response => ({ code, data })
const ok = (data?: Uint8Array) => response(0x2001, data)
const refused = () => response(0x201c)

function info(model: string, firmware: string): Uint8Array {
  const operations = [0x1001, 0x1002, 0x1003, 0x1007, 0x1009, 0x1015, 0x1016, 0x900c, 0x900d]
  const props = [0xd16e, 0xd183, 0xd185, ...Array.from({ length: 26 }, (_, i) => 0xd18c + i)]
  const list = (v: number[]) => [...u32(v.length), ...v.flatMap((n) => [...u16(n)])]
  return Uint8Array.of(
    ...u16(100),
    ...u32(0),
    ...u16(100),
    0,
    ...u16(0),
    ...list(operations),
    ...list([]),
    ...list(props),
    ...list([]),
    ...list([]),
    ...encodeString('FUJIFILM'),
    ...encodeString(model),
    ...encodeString(firmware),
    0
  )
}

function initialSlots(config: Simulation): SlotBytes {
  if (config.initial_slots) return structuredClone(config.initial_slots)
  const slots: SlotBytes = {}
  for (let i = 1; i <= (config.slot_count ?? 7); i++) {
    const slot = config.backup?.slots.find((s) => s.number === i)
    const name = ['Provia', 'Classic Chrome', 'Acros', 'Reala Ace', 'Velvia', 'Astia', 'Classic Neg'][i - 1]
    const values = slot?.settings ?? {
      d190: 100,
      d191: 0,
      d192: [1, 11, 12, 20, 2, 3, 17][i - 1],
      d193: 0,
      d194: 0,
      d195: 1,
      d196: 1,
      d197: 1,
      d198: 1,
      d199: 2,
      d19a: 0,
      d19b: 0,
      d19c: 5600,
      d19d: 0,
      d19e: 0,
      d19f: 0,
      d1a0: 0,
      d1a1: 0x2000,
      d1a2: 0,
    }
    slots[i] = {
      d18d: hex(encodeString(slot?.name ?? name)),
      d18e: '0700',
      d18f: '0400',
      d1a3: '0100',
      d1a4: '0100',
    }
    for (const [key, value] of Object.entries(values)) slots[i][key] = hex(u16(value))
  }
  return slots
}

/** Deliberately lacks the image sections required by the physical USB path. */
export function simulatedRAF(model = 'X100VI'): Uint8Array {
  const raw = new Uint8Array(256)
  raw.set(new TextEncoder().encode('FUJIFILMCCD-RAW '))
  raw.set(new TextEncoder().encode(model), 28)
  return raw
}

function profile(): Uint8Array {
  const bytes = new Uint8Array(625)
  bytes.set(u16(29))
  bytes.set(encodeString('FF179503'), 2)
  const fields = [0, 2, 7, 7, 2, 0, 200, 0, 1, 1, 1, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0x2000, 1, 2, 0, 0, 1]
  fields.forEach((value, i) => bytes.set(u32(value), 509 + i * 4))
  return bytes
}

// Self-contained 8x8 flat gray JPEG. Every rehearsal produces this same placeholder.
const gray =
  '/9j/2wBDAAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQH/wAALCAAIAAgBAREA/8QAJgABAAAAAAAAAAAAAAAAAAAAABABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQAAPwA//9k='

export class SimulatedCamera implements Transport {
  readonly simulated = true
  readonly commands: string[] = []
  readonly slots: SlotBytes
  readonly config: Simulation
  selected = 1
  #closed = false
  #sets = 0
  #expected = 0
  #loaded = false
  #patched = false
  #handle = 0
  #pending = false

  constructor(options: Simulation = {}) {
    this.config = structuredClone(options)
    const count = options.slot_count ?? 7
    if (!Number.isInteger(count) || count < 1 || count > 7) throw new Error('Invalid slot count')
    this.slots = initialSlots(this.config)
  }

  async close() {
    this.#closed = true
  }

  async request(
    op: number,
    params: readonly number[] = [],
    data?: Uint8Array,
    signal?: AbortSignal
  ): Promise<Response> {
    signal?.throwIfAborted()
    if (this.#closed) throw new Error('Simulated camera is disconnected')
    const config = this.config
    const key = params[0]?.toString(16)
    const slot = this.slots[this.selected]
    this.commands.push(
      op === 0x1015
        ? 'get ' + key
        : op === 0x1016
          ? 'set ' + key + ' ' + (data && data.length < 256 ? hex(data) : '[profile]')
          : op.toString(16)
    )
    switch (op) {
      case 0x1001:
        return ok(info(config.model ?? config.backup?.model ?? 'X100VI', config.firmware ?? '1.32'))
      case 0x1015:
        if (key === 'd16e') return ok(u16(config.mode ?? 6))
        if (key === 'd18c') return ok(u16(this.selected))
        if (key === 'd185' && this.#loaded) return ok(profile())
        return slot?.[key] === undefined ? response(0x200a) : ok(unhex(slot[key]))
      case 0x1016: {
        if (!data) return refused()
        if (++this.#sets === config.disconnect_on_write) {
          this.#closed = true
          throw new Error('Simulated camera disconnected during write')
        }
        if (config.reject_props?.includes(key) || config.reject_values?.[key]?.includes(hex(data)))
          return refused()
        if (config.ignore_writes?.includes(key)) return ok()
        if (key === 'd18c') {
          const n = word(data)
          if (!this.slots[n] || n > (config.slot_count ?? 7)) return refused()
          this.selected = n
        } else if (key === 'd185' && this.#loaded && data.length === 625) {
          this.#patched = true
        } else if (key === 'd183' && this.#patched && [0, 1].includes(word(data))) {
          if (!config.stuckRender) {
            this.#handle++
            this.#pending = true
          }
          this.#patched = false
        } else if (params[0] >= 0xd18d && params[0] <= 0xd1a4) {
          if (key === 'd19f' && config.reject_color_in_monochrome && isMono(word(unhex(slot.d192))))
            return refused()
          slot[key] =
            key === 'd18d' && config.empty_name_is_one_null && hex(data) === '00' ? '010000' : hex(data)
        } else return refused()
        return ok()
      }
      case 0x900c:
        if (!data || data.length !== 82) return refused()
        this.#expected = new DataView(data.buffer, data.byteOffset).getUint32(8, true)
        this.#loaded = this.#patched = false
        return ok()
      case 0x900d:
        if (!this.#expected || data?.length !== this.#expected) return refused()
        this.#expected = 0
        this.#loaded = true
        return ok()
      case 0x1007:
        return ok(Uint8Array.from(this.#pending ? [...u32(1), ...u32(this.#handle)] : u32(0)))
      case 0x1009:
        if (!this.#pending || params[0] !== this.#handle) return response(0x2009)
        this.#pending = false
        return ok(
          config.corruptJpeg ? Uint8Array.of(255, 216) : Uint8Array.from(atob(gray), (c) => c.charCodeAt(0))
        )
      default:
        return response(0x2005)
    }
  }
}
export { simulatedUSB } from './usb-simulator.js'
