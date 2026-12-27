import { type Settings, type Transport, u16, validateSettings, word } from './protocol.js'
import { checkJpeg, checkRaf, maxRafBytes, rafInfo } from './raw-image.js'
import { patchRawProfile } from './raw-profile.js'

export type RawInput =
  | File
  | {
      readonly name: string
      load(signal?: AbortSignal): Uint8Array | Promise<Uint8Array>
    }

export interface RawLook {
  readonly name: string
  readonly settings: Settings
}

export interface DevelopProgress {
  readonly stage: 'load' | 'upload' | 'render' | 'ready'
  readonly photo: string
  readonly photoIndex: number
  readonly look?: string
  readonly lookIndex?: number
}

export interface DevelopOptions {
  readonly signal?: AbortSignal
  /** Deadline for the camera to produce a new object after D183. Default 30 seconds. */
  readonly renderTimeoutMs?: number
  /** Delay between object-list polls. Default 100 ms. */
  readonly pollIntervalMs?: number
  /** Single-shot development requires this handler if adjustments cannot be honored exactly. */
  readonly onNote?: (message: string) => void
  /** Indices start at zero. A failure stops the batch at the last reported operation. */
  readonly onProgress?: (event: DevelopProgress) => void
}

export interface DevelopedPhoto {
  readonly photo: string
  readonly photoIndex: number
  readonly look: string
  readonly lookIndex: number
  /** Unique within the batch. The caller controls persistence and checks for existing files. */
  readonly filename: string
  readonly jpeg: Uint8Array
  readonly notes: readonly string[]
}

function delay(ms: number, signal?: AbortSignal): Promise<void> {
  signal?.throwIfAborted()
  return new Promise((resolve, reject) => {
    const cancel = () => {
      clearTimeout(timer)
      reject(signal?.reason)
    }
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', cancel)
      resolve()
    }, ms)
    signal?.addEventListener('abort', cancel, { once: true })
  })
}

// The only writes are the temporary RAF upload, D185 profile and D183 trigger.
// Never retry writes, missing responses or transport failures.
async function request(
  transport: Transport,
  signal: AbortSignal | undefined,
  op: number,
  params: number[],
  body?: Uint8Array
): Promise<Uint8Array> {
  for (let attempt = 0; ; ++attempt) {
    signal?.throwIfAborted()
    const { code, data } = await transport.request(op, params, body, signal)
    signal?.throwIfAborted()
    if (code === 0x2001 && data instanceof Uint8Array) return data
    if (body || code !== 0x2019 || attempt >= 3) {
      const status = Number.isInteger(code) ? '0x' + code.toString(16) : 'missing response'
      throw new Error(
        `RAW command 0x${op.toString(16)} failed (${status}). Stopped without replaying the operation.`
      )
    }
    await delay(150 * (attempt + 1), signal)
  }
}

async function handles(transport: Transport, signal?: AbortSignal): Promise<Set<number>> {
  const data = await request(transport, signal, 0x1007, [0xffffffff, 0, 0])
  const view = new DataView(data.buffer, data.byteOffset, data.byteLength)
  if (data.length < 4 || data.length !== 4 + 4 * view.getUint32(0, true)) {
    throw new Error('Malformed RAW object list')
  }
  const seen = new Set<number>()
  for (let i = 4; i < data.length; i += 4) {
    const handle = view.getUint32(i, true)
    if (!handle || handle === 0xffffffff || seen.has(handle)) throw new Error('Invalid RAW object handle')
    seen.add(handle)
  }
  return seen
}

async function waitForFresh(transport: Transport, before: Set<number>, options: DevelopOptions) {
  const timeout = new AbortController()
  const signal = options.signal ? AbortSignal.any([options.signal, timeout.signal]) : timeout.signal
  const timer = setTimeout(
    () =>
      timeout.abort(
        new DOMException(
          'RAW conversion timed out. Switch the camera off for three seconds and reconnect before another attempt.',
          'TimeoutError'
        )
      ),
    options.renderTimeoutMs ?? 30_000
  )
  try {
    while (true) {
      const current = await handles(transport, signal)
      const added = [...current].filter((h) => !before.has(h))
      if (added.length > 1 || current.size !== before.size + added.length) {
        throw new Error('Ambiguous RAW object list. Stopped before downloading.')
      }
      if (added.length === 1) return added[0]
      await delay(options.pollIntervalMs ?? 100, signal)
    }
  } finally {
    clearTimeout(timer)
  }
}

async function requireRawMode(transport: Transport, signal?: AbortSignal) {
  const mode = await request(transport, signal, 0x1015, [0xd16e])
  if (word(mode) !== 6) throw new Error('Select USB RAW CONV./BACKUP RESTORE and reconnect')
}

async function render(transport: Transport, profile: Uint8Array, options: DevelopOptions) {
  // The consumer may have spent time saving the previous JPEG before requesting this one.
  await requireRawMode(transport, options.signal)
  const before = await handles(transport, options.signal)
  await request(transport, options.signal, 0x1016, [0xd185], profile)
  await request(transport, options.signal, 0x1016, [0xd183], u16(1))
  const handle = await waitForFresh(transport, before, options)
  const jpeg = await request(transport, options.signal, 0x1009, [handle])
  await checkJpeg(jpeg, transport.simulated === true)
  options.signal?.throwIfAborted()
  // No DeleteObject. Browser downloads don't prove durable storage on the host.
  return jpeg
}

async function upload(
  transport: Transport,
  model: string,
  input: RawInput,
  options: DevelopOptions,
  progress: { photo: string; photoIndex: number }
) {
  const { signal } = options
  options.onProgress?.({ stage: 'load', ...progress })
  signal?.throwIfAborted()
  let raw: Uint8Array
  if ('load' in input) {
    const bytes = await input.load(signal)
    if (!(bytes instanceof Uint8Array) || bytes.length > maxRafBytes)
      throw new Error('Expected at most 512 MiB of RAF bytes')
    raw = new Uint8Array(bytes) // Snapshot caller-owned data before asynchronous USB operations.
  } else {
    if (input.size > maxRafBytes) throw new Error('RAF exceeds 512 MiB')
    raw = new Uint8Array(await input.arrayBuffer())
  }
  signal?.throwIfAborted()
  checkRaf(raw, model, transport.simulated === true)
  options.onProgress?.({ stage: 'upload', ...progress })
  await requireRawMode(transport, signal)
  await request(transport, signal, 0x900c, [0, 0, 0], rafInfo(raw.length))
  await request(transport, signal, 0x900d, [], raw)
  return request(transport, signal, 0x1015, [0xd185])
}

function label(name: string): string {
  if (typeof name !== 'string' || !name.trim()) throw new Error('Every RAF and look needs a name')
  return name.trim()
}

function safe(name: string) {
  return name.replace(/[^\w-]+/g, '-').slice(0, 48)
}

/**
 * Upload one RAF at a time and stream one camera JPEG per look, in input order.
 * Each look starts from the same unmodified profile. Stopping iteration prevents
 * new work. A thrown error stops the entire batch and leaves prior outputs intact.
 */
export async function* developBatch(
  transport: Transport,
  model: string,
  inputs: Iterable<RawInput> | AsyncIterable<RawInput>,
  looks: readonly RawLook[],
  options: DevelopOptions = {}
): AsyncGenerator<DevelopedPhoto> {
  options = { ...options }
  const { signal, renderTimeoutMs = 30_000, pollIntervalMs = 100 } = options
  signal?.throwIfAborted()
  if (model.toUpperCase() !== 'X100VI') throw new Error('RAW development requires an X100VI')
  if (![renderTimeoutMs, pollIntervalMs].every((v) => Number.isInteger(v) && v > 0 && v <= 2_147_483_647)) {
    throw new RangeError('RAW timeouts and poll intervals must be positive integer milliseconds')
  }
  if (!Array.isArray(looks) || !looks.length) throw new Error('Provide at least one look')
  const plan = Array.from(looks, (look) => {
    const settings = look.settings
    validateSettings(settings)
    const copy: Settings = { ...settings }
    validateSettings(copy)
    return { name: label(look.name), settings: copy }
  })
  let photoIndex = 0
  for await (const input of inputs) {
    signal?.throwIfAborted()
    const photo = label(input.name)
    const base = await upload(transport, model, input, options, { photo, photoIndex })
    for (const [lookIndex, { name: look, settings }] of plan.entries()) {
      const info = { photo, photoIndex, look, lookIndex }
      options.onProgress?.({ stage: 'render', ...info })
      const { profile, notes } = patchRawProfile(base, settings)
      for (const message of notes) options.onNote?.(message)
      const jpeg = await render(transport, profile, options)
      const stem = safe(photo.replace(/\.raf$/i, ''))
      const filename = `${photoIndex + 1}-${lookIndex + 1}_${stem}__${safe(look)}${transport.simulated ? '.REHEARSAL' : ''}.jpg`
      options.onProgress?.({ stage: 'ready', ...info })
      yield { ...info, filename, jpeg, notes }
      signal?.throwIfAborted()
    }
    ++photoIndex
  }
  if (!photoIndex) throw new Error('Provide at least one RAF')
}

export async function develop(
  transport: Transport,
  model: string,
  raw: Uint8Array,
  settings: Settings,
  options: DevelopOptions = {}
): Promise<Uint8Array> {
  const onNote =
    options.onNote ??
    ((message: string) => {
      throw new Error(
        message + ' Supply onNote to review adjustments or use developBatch for per-photo notes.'
      )
    })
  const input = { name: 'photo.RAF', load: () => raw }
  for await (const result of developBatch(transport, model, [input], [{ name: 'look', settings }], {
    ...options,
    onNote,
  })) {
    return result.jpeg
  }
  throw new Error('No camera result')
}
