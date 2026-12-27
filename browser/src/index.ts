import {
  checkSlot,
  parseDeviceInfo,
  supportedFirmware,
  word,
  type Backup,
  type Settings,
  type Transport,
} from './protocol.js'
import { parseBackup, stringifyBackup } from './backup.js'
import { openUSB, type USBOptions } from './usb.js'
import { prepare, SlotSession, type WriteOptions, type WriteResult } from './slots.js'
import {
  develop,
  developBatch,
  type RawInput,
  type RawLook,
  type DevelopOptions,
  type DevelopedPhoto,
} from './develop.js'

export * from './backup.js'
export { supportedFirmware, type Backup, type Settings, type Slot, type Transport } from './protocol.js'
export type { RawInput, RawLook, DevelopOptions, DevelopProgress, DevelopedPhoto } from './develop.js'
export type { WriteOptions, WriteResult } from './slots.js'
export type { USBOptions }

export interface Permissions {
  /** Persistent recipe changes require separate per-operation backup confirmation. */
  allowWrites?: boolean
  /** Independent permission to upload RAFs and trigger the camera's RAW converter. */
  allowDevelop?: boolean
  /** Sessions honor this deny list for both writing and restoring. */
  protectedSlots?: readonly number[]
}

export interface CameraInfo {
  readonly model: string
  readonly firmware: string
  readonly simulated: boolean
  readonly supported: boolean
}

export interface Camera {
  readonly info: CameraInfo
  backup(signal?: AbortSignal): Promise<Backup>
  writeRecipe(number: number, look: RawLook, options: WriteOptions): Promise<WriteResult>
  /** Restores look fields in one explicit slot of a same-model backup. */
  restoreSlot(backup: Backup, number: number, options: WriteOptions): Promise<WriteResult>
  develop(raw: Uint8Array, settings: Settings, options?: DevelopOptions): Promise<Uint8Array>
  developBatch(
    inputs: Iterable<RawInput> | AsyncIterable<RawInput>,
    looks: readonly RawLook[],
    options?: DevelopOptions
  ): AsyncGenerator<DevelopedPhoto>
  close(): Promise<void>
}

function permissionsOf(options: Permissions): Permissions {
  return {
    allowWrites: options.allowWrites === true,
    allowDevelop: options.allowDevelop === true,
    protectedSlots: Array.from(options.protectedSlots ?? []),
  }
}

class Session implements Camera {
  #closed = false
  #busy = false
  readonly #permissions: Permissions
  readonly #io: Transport
  readonly #identity: CameraInfo

  constructor(io: Transport, info: CameraInfo, permissions: Permissions) {
    this.#io = io
    this.#identity = Object.freeze(info)
    this.#permissions = permissions
    for (const n of this.#permissions.protectedSlots!) checkSlot(n)
  }
  get info() {
    return this.#identity
  }

  #acquire() {
    if (this.#closed) throw new Error('Camera session is closed')
    if (this.#busy) throw new Error('Camera session is busy. Finish or cancel the current operation first.')
    if (!this.#identity.supported)
      throw new Error('Unsupported model or firmware. This session is identification only.')
    this.#busy = true
  }

  async #slots<T>(signal: AbortSignal | undefined, fn: (s: SlotSession) => Promise<T>) {
    this.#acquire()
    try {
      signal?.throwIfAborted()
      const r = await this.#io.request(0x1015, [0xd16e], undefined, signal)
      if (r.code !== 0x2001 || word(r.data) !== 6)
        throw new Error('Select USB RAW CONV./BACKUP RESTORE and reconnect')
      const session = new SlotSession(this.#io, signal)
      return await session.run(() => fn(session))
    } finally {
      this.#busy = false
    }
  }

  backup(signal?: AbortSignal) {
    return this.#slots(signal, (s) => s.backup())
  }

  #canEdit(number: number, options: WriteOptions) {
    checkSlot(number)
    if (!this.#permissions.allowWrites)
      throw new Error('Recipe writes disabled. Open a session with allowWrites.')
    if (this.#permissions.protectedSlots!.includes(number)) throw new Error('C' + number + ' is protected')
    if (typeof options?.saveBackup !== 'function') throw new Error('A saveBackup callback is required')
  }

  async writeRecipe(number: number, look: RawLook, options: WriteOptions) {
    this.#canEdit(number, options)
    const target = prepare({ number, name: look.name, settings: look.settings }, false)
    const save = options.saveBackup
    return this.#slots(options.signal, (s) => s.write(target, false, save))
  }

  async restoreSlot(backup: Backup, number: number, options: WriteOptions) {
    this.#canEdit(number, options)
    const copy = parseBackup(stringifyBackup(backup))
    if (copy.model !== this.#identity.model) throw new Error('Backup model does not match this camera')
    const saved = copy.slots.find((s) => s.number === number)
    if (!saved) throw new Error('No C' + number + ' in this backup')
    const target = prepare(saved, true)
    const save = options.saveBackup
    return this.#slots(options.signal, (s) => s.write(target, true, save))
  }

  async develop(raw: Uint8Array, settings: Settings, options?: DevelopOptions) {
    if (!this.#permissions.allowDevelop) throw new Error('Use allowDevelop to enable RAW conversion')
    this.#acquire()
    try {
      return await develop(this.#io, this.#identity.model, raw, settings, options)
    } finally {
      this.#busy = false
    }
  }

  async *developBatch(
    inputs: Iterable<RawInput> | AsyncIterable<RawInput>,
    looks: readonly RawLook[],
    options?: DevelopOptions
  ) {
    if (!this.#permissions.allowDevelop) throw new Error('Use allowDevelop to enable RAW conversion')
    this.#acquire()
    try {
      yield* developBatch(this.#io, this.#identity.model, inputs, looks, options)
    } finally {
      this.#busy = false
    }
  }

  async close() {
    if (this.#busy) throw new Error('Camera session is busy. Cancel or end iteration before closing.')
    if (this.#closed) return
    this.#closed = true
    await this.#io.close()
  }
}

/** Takes ownership of an already-open transport. Useful for testing without navigator.usb. */
export async function connectTransport(
  io: Transport,
  permissions: Permissions = {},
  signal?: AbortSignal
): Promise<Camera> {
  try {
    const allowed = permissionsOf(permissions)
    signal?.throwIfAborted()
    const result = await io.request(0x1001, [], undefined, signal)
    if (result.code !== 0x2001) throw new Error('Could not identify the connected camera')
    const identity = parseDeviceInfo(result.data)
    const supported = identity.model === 'X100VI' && supportedFirmware.includes(identity.firmware)
    return new Session(io, { ...identity, supported, simulated: io.simulated === true }, allowed)
  } catch (error) {
    await io.close().catch(() => {})
    throw error
  }
}

/** Call inside a click handler. No saved grants are scanned and no automatic reconnect is attempted. */
export async function connect(options: USBOptions & Permissions = {}): Promise<Camera> {
  const allowed = permissionsOf(options)
  const { signal } = options
  return connectTransport(await openUSB(options), allowed, signal)
}
