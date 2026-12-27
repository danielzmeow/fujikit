/** Strings are four lowercase hexadecimal PTP property codes. Signed values use UInt16 wire bits. */
export type Settings = Readonly<Record<string, number>>
export interface Slot {
  readonly number: number
  readonly name: string
  readonly settings: Settings
}
export interface Backup {
  readonly kind: 'fuji-slots'
  readonly model: string
  readonly slots: readonly Slot[]
}
export interface Response {
  code: number
  data: Uint8Array
  params?: readonly number[]
}
export interface Transport {
  readonly simulated?: boolean
  request(
    operation: number,
    params?: readonly number[],
    data?: Uint8Array,
    signal?: AbortSignal
  ): Promise<Response>
  close(): Promise<void>
}

export function u16(n: number): Uint8Array {
  return Uint8Array.of(n & 255, n >>> 8)
}

export function word(data: Uint8Array): number {
  if (data.length !== 2) throw new Error('Expected a two-byte property')
  return data[0] | (data[1] << 8)
}

export function encodeString(s: string): Uint8Array {
  if (s.length === 0) return Uint8Array.of(0)
  if (s.includes('\0') || s.length > 254) throw new Error('Invalid PTP string')
  const out = new Uint8Array(s.length * 2 + 3)
  out[0] = s.length + 1
  for (let i = 0; i < s.length; i++) out.set(u16(s.charCodeAt(i)), 1 + 2 * i)
  return out
}

function decodeString(data: Uint8Array): string {
  const n = data[0]
  if (data.length !== 1 + n * 2 || (n && (data[data.length - 1] || data[data.length - 2]))) {
    throw new Error('Malformed PTP string')
  }
  const s = new TextDecoder('utf-16le', { fatal: true, ignoreBOM: true }).decode(data.subarray(1, -2))
  if (s.includes('\0')) throw new Error('Embedded NUL in PTP string')
  return s
}

export function slotName(data: Uint8Array): string {
  const name = decodeString(data)
  if (!/^[ -~]{0,25}$/.test(name)) throw new Error('Slot name cannot be saved losslessly in fuji-slots')
  return name
}

export function checkSlot(n: number): void {
  if (!Number.isInteger(n) || n < 1 || n > 7) throw new RangeError('Expected a slot from C1 to C7')
}

export function parseDeviceInfo(data: Uint8Array) {
  // PTP 1.0 DeviceInfo. Do not retain the trailing device serial.
  const view = new DataView(data.buffer, data.byteOffset, data.byteLength)
  let offset = 8
  const str = () => {
    const start = offset
    offset += 1 + 2 * view.getUint8(start)
    return decodeString(data.subarray(start, offset))
  }
  str()
  offset += 2
  for (let i = 0; i < 5; i++) offset += 4 + 2 * view.getUint32(offset, true)
  const manufacturer = str().trim()
  const model = str()
    .trim()
    .replace(/^FUJIFILM\s+/i, '')
  const firmware = str().trim()
  if (!/^FUJIFILM(?: CORPORATION)?$/i.test(manufacturer) || !model)
    throw new Error('Expected a Fujifilm camera')
  return { model, firmware }
}

export const supportedFirmware = Object.freeze(['1.10', '1.31', '1.32'])
export const fields = Array.from({ length: 19 }, (_, i) => (0xd190 + i).toString(16))
export const isMono = (sim: number) => (sim >= 6 && sim <= 10) || (sim >= 12 && sim <= 15)

// Wire ranges from FujiCodes.swift and RecipeArchiveSlot.swift. Preservation and writing
// are separate: a backup may contain future codes that this client must never send.
function valid(key: string, value: number): boolean {
  if (!Number.isInteger(value) || value < 0 || value > 65535) return false
  const dial = (lo: number, hi: number, step = 10) => {
    const signed = (value << 16) >> 16
    return signed >= lo && signed <= hi && signed % step === 0
  }
  switch (key) {
    case 'd190':
      return [0, 100, 200, 400, 0xffff].includes(value)
    case 'd191':
      return [0, 1, 2, 0x8000].includes(value)
    case 'd192':
      return value >= 1 && value <= 20
    case 'd193':
    case 'd194':
      return dial(-180, 180)
    case 'd195':
      return value >= 1 && value <= 7
    case 'd196':
    case 'd197':
    case 'd198':
      return value >= 1 && value <= 3
    case 'd199':
      return [2, 4, 6, 8, 0x8001, 0x8002, 0x8003, 0x8006, 0x8007, 0x8020, 0x8021].includes(value)
    case 'd19a':
    case 'd19b':
      return dial(-9, 9, 1)
    case 'd19c':
      return value === 0 || dial(2500, 10000)
    case 'd19d':
    case 'd19e':
      return dial(-20, 40, 5)
    case 'd19f':
    case 'd1a0':
      return dial(-40, 40)
    case 'd1a1':
      return value <= 0x8000 && value % 0x1000 === 0
    case 'd1a2':
      return dial(-50, 50)
    default:
      return false
  }
}

export function validateSettings(settings: Settings): void {
  if (
    typeof settings !== 'object' ||
    !settings ||
    ![null, Object.prototype].includes(Object.getPrototypeOf(settings))
  )
    throw new Error('Expected a settings record')
  for (const [key, value] of Object.entries(settings)) {
    if (!valid(key, value)) throw new Error('Unsupported setting or value for ' + key)
  }
  if (settings.d199 === 0x8007 && !settings.d19c)
    throw new Error('Kelvin white balance requires a temperature')
}
