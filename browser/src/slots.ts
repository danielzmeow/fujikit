import {
  checkSlot,
  encodeString,
  fields,
  isMono,
  slotName,
  u16,
  validateSettings,
  word,
  type Backup,
  type Settings,
  type Slot,
  type Transport,
} from './protocol.js'
import { parseBackup, stringifyBackup } from './backup.js'

export interface WriteOptions {
  /** Save to durable storage. Return true only after the complete file has been saved. */
  saveBackup: (json: string) => boolean | Promise<boolean>
  signal?: AbortSignal
}

export interface WriteResult {
  before: Backup
  after: Backup
  target: number
  /** Dormant fields omitted by the camera's mode or normalized grain. */
  notes: string[]
}

const mandatory = fields.filter((k) => !['d193', 'd194', 'd19c'].includes(k))
const activeKeys = (settings: Settings) => {
  const keys = [...mandatory]
  if (settings.d199 === 0x8007) keys.push('d19c')
  return keys
}
const grainOff = (v: number) => [1, 6, 7].includes(v)

function restorable(slot: Slot) {
  validateSettings(slot.settings)
  for (const key of activeKeys(slot.settings)) {
    if (!(key in slot.settings)) throw new Error('Incomplete recovery data for C' + slot.number + ' ' + key)
  }
}

/** Produce a fixed, ordered list. No file controls a PTP opcode, property address or payload size. */
function plan(target: Slot, original: Slot, restoring: boolean) {
  const wanted = target.settings
  const base = original.settings
  const notes: string[] = []
  const order: [string, number][] = []
  const add = (key: string, value = wanted[key]) => {
    if (value !== undefined) order.push([key, value])
  }

  const mono = isMono(wanted.d192)
  const kelvin = wanted.d199 === 0x8007
  const hasTone = ['d190', 'd19d', 'd19e'].some((key) => wanted[key] !== undefined)
  if (hasTone && wanted.d191 === undefined && base.d191 !== 0) {
    throw new Error('Specify D-Range Priority Off before changing locked tones')
  }
  const locked = !!wanted.d191
  const differs = (key: string) => wanted[key] !== undefined && wanted[key] !== base[key]
  // Restore dormant values before re-applying their gates. A plain recipe should not
  // switch to an unrelated simulation just to modify an inactive dial.
  if (restoring && mono && differs('d19f')) {
    add('d192', 1)
    add('d19f')
  }
  if (restoring && !mono && (differs('d193') || differs('d194'))) {
    add('d192', 12)
    add('d193')
    add('d194')
  }
  if (restoring && !kelvin && differs('d19c') && wanted.d19c) {
    add('d199', 0x8007)
    add('d19c')
  }
  add('d192')
  if (!locked || restoring) {
    if (hasTone || wanted.d191 !== undefined) add('d191', 0)
    add('d190')
  } else {
    add('d191')
    notes.push('D-Range Priority controls dynamic range and tone')
  }
  if (mono) {
    add('d193')
    add('d194')
    if (!restoring && differs('d19f')) notes.push('Color is inactive in monochrome')
  } else if (!restoring && (differs('d193') || differs('d194'))) notes.push('Monochrome tint is inactive')
  add('d195', grainOff(wanted.d195) ? 1 : wanted.d195)
  if (wanted.d195 > 5) notes.push('Grain Off restored without a stored grain size')
  for (const key of ['d196', 'd197', 'd198', 'd199']) add(key)
  if (kelvin) add('d19c')
  else if (!restoring && differs('d19c')) notes.push('Kelvin temperature is inactive')
  add('d19a')
  add('d19b')
  if (!locked || restoring) {
    add('d19d')
    add('d19e')
  }
  if (!mono) add('d19f')
  add('d1a0')
  add('d1a1')
  add('d1a2')
  if (locked && restoring) add('d191')
  return { order, notes }
}

function compare(expected: Slot, observed: Slot) {
  if (expected.name !== observed.name) throw new Error('C' + expected.number + ' name mismatch')
  const keys = new Set([...Object.keys(expected.settings), ...Object.keys(observed.settings)])
  for (const key of keys) {
    const a = expected.settings[key],
      b = observed.settings[key]
    if (a === b || (key === 'd195' && grainOff(a) && grainOff(b))) continue
    throw new Error('C' + expected.number + ' ' + key + ' readback mismatch')
  }
}

export class SlotSession {
  #disconnected = false
  constructor(
    private readonly io: Transport,
    private readonly signal?: AbortSignal
  ) {}

  async #request(op: number, key: number, data?: Uint8Array) {
    this.signal?.throwIfAborted()
    try {
      return await this.io.request(op, [key], data, this.signal)
    } catch (error) {
      this.#disconnected = true
      throw error
    }
  }

  async #get(key: number, optional = false) {
    const r = await this.#request(0x1015, key)
    if (optional && r.code === 0x200a) return undefined
    if (r.code !== 0x2001)
      throw new Error('Cannot read ' + key.toString(16) + ' (' + r.code.toString(16) + ')')
    return r.data
  }

  async #set(key: number, value: Uint8Array) {
    if (!this.io.simulated && key !== 0xd18c) await new Promise((r) => setTimeout(r, 20))
    const r = await this.#request(0x1016, key, value)
    if (r.code !== 0x2001)
      throw new Error('Camera refused ' + key.toString(16) + ' (' + r.code.toString(16) + ')')
  }

  async #cursor() {
    const n = word((await this.#get(0xd18c))!)
    checkSlot(n)
    return n
  }

  async #mode() {
    if (word((await this.#get(0xd16e))!) !== 6) throw new Error('Camera mode changed')
  }

  async #select(n: number) {
    await this.#set(0xd18c, u16(n))
    if (!this.io.simulated) await new Promise((r) => setTimeout(r, 100))
    if ((await this.#cursor()) !== n) throw new Error('Camera did not select C' + n)
  }

  async run<T>(work: () => Promise<T>): Promise<T> {
    const first = await this.#cursor()
    let failed = true
    try {
      const result = await work()
      failed = false
      return result
    } finally {
      if (!this.#disconnected && !this.signal?.aborted) {
        try {
          await this.#mode()
          await this.#select(first)
        } catch (error) {
          if (!failed) throw error
        }
      }
    }
  }

  async #read(number: number): Promise<Slot> {
    await this.#select(number)
    const name = slotName((await this.#get(0xd18d))!)
    const settings: Record<string, number> = {}
    for (const key of fields) {
      const data = await this.#get(parseInt(key, 16), !mandatory.includes(key))
      if (data) settings[key] = word(data)
    }
    if (settings.d199 === 0x8007 && !settings.d19c) throw new Error('Incomplete Kelvin setting on C' + number)
    return { number, name, settings }
  }

  async backup(): Promise<Backup> {
    const slots: Slot[] = []
    for (let n = 1; n <= 7; n++) slots.push(await this.#read(n))
    return { kind: 'fuji-slots', model: 'X100VI', slots }
  }

  async write(target: Slot, restoring: boolean, save: WriteOptions['saveBackup']): Promise<WriteResult> {
    const before = await this.backup()
    const original = before.slots[target.number - 1]
    restorable(original)
    if (original.settings.d190 === 0xffff) throw new Error('Cannot ensure recovery of DR Auto on this slot')
    const { order, notes } = plan(target, original, restoring)
    // Optional words that would be created or cleared cannot be rolled back with
    // a look-only backup. Reject such a change before the first content write.
    for (const key of ['d193', 'd194', 'd19c']) {
      const was = original.settings[key],
        next = target.settings[key]
      const changes = order.some(([prop, n]) => prop === key && n !== was)
      if (
        (changes && (was === undefined || (key === 'd19c' && !was))) ||
        (restoring &&
          ((was !== undefined && next === undefined) || (key === 'd19c' && next === 0 && was !== 0)))
      ) {
        throw new Error('Cannot safely recover dormant ' + key + ' on C' + target.number)
      }
    }
    const expected = restoring ? target.settings : { ...original.settings, ...Object.fromEntries(order) }
    if ((await save(stringifyBackup(before))) !== true) throw new Error('Backup save was not confirmed')
    // The caller may have spent time in a file picker. Recheck contents, cursor and mode.
    await this.#mode()
    compare(original, await this.#read(target.number))
    if (word((await this.#get(0xd16e))!) !== 6 || (await this.#cursor()) !== target.number) {
      throw new Error('Camera mode or selection changed after backup')
    }
    try {
      await this.#set(0xd18d, encodeString(target.name))
      for (const [key, value] of order) await this.#set(parseInt(key, 16), u16(value))
      const after = await this.backup()
      for (const slot of after.slots) {
        compare(
          slot.number === target.number ? { ...target, settings: expected } : before.slots[slot.number - 1],
          slot
        )
      }
      return { before, after, target: target.number, notes }
    } catch (error) {
      throw new Error(
        'C' +
          target.number +
          ' may have changed. Keep the backup and inspect before retrying. ' +
          (error instanceof Error ? error.message : String(error)),
        { cause: error }
      )
    }
  }
}

/** Copy input synchronously, before any user callbacks or device operations. */
export function prepare(slot: Slot, restoring: boolean): Slot {
  const target = parseBackup(stringifyBackup({ kind: 'fuji-slots', model: 'X100VI', slots: [slot] })).slots[0]
  if (!target?.settings.d192) throw new Error('A film simulation is required')
  validateSettings(target.settings)
  if (restoring) restorable(target)
  if (target.settings.d190 === 0xffff && (restoring || !target.settings.d191)) {
    throw new Error('Cannot safely write the DR Auto readback sentinel')
  }
  if (target.settings.d19c && target.settings.d199 === undefined) {
    throw new Error('Specify white balance when supplying temperature')
  }
  return target
}
