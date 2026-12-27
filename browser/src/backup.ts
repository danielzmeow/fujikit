import type { Backup, Slot } from './protocol.js'
import { encodeJSON, object, parseJSON, range } from './recipe-json.js'
import { decodeWords, encodeWords, parseArchive, type Archive } from './recipe-archive.js'

export {
  parseArchive,
  parseRecipes,
  stringifyArchive,
  type Archive,
  type Recipe,
  type Extras,
} from './recipe-archive.js'

export interface ConversionOptions {
  /** Review losses before using a conversion. This never permits malformed settings. */
  allowLossy?: boolean
}

function checkLosses(losses: string[], options: ConversionOptions) {
  if (losses.length && options.allowLossy !== true)
    throw Error('Would lose information: ' + losses.join(', '))
}

function modelName(value: unknown): string {
  if (typeof value !== 'string' || !value.trim() || value.length > 254 || /[\x00-\x1f\x7f]/.test(value)) {
    throw Error('Expected camera model')
  }
  return value
}

function slotName(name: unknown): string {
  if (typeof name !== 'string' || !/^[\x20-\x7e]{0,25}$/.test(name)) {
    throw Error('fuji-slots requires a printable ASCII name of at most 25 characters')
  }
  return name
}

function readSlot(value: unknown): Slot {
  object(value, ['number', 'name', 'settings'])
  const { number, name, settings } = value
  range(number, 'slot', 1, 7)
  if (!settings || typeof settings !== 'object' || Array.isArray(settings))
    throw Error('Expected settings object')
  const words: Record<string, number> = {}
  for (const [key, word] of Object.entries(settings)) {
    // Preserve even unrecognized words in the interchange file. This is NOT a
    // hardware write list. The camera API has its own much narrower allowlist.
    if (!/^d1[9a][0-9a-f]$/.test(key)) throw Error('Invalid fuji-slots property ID')
    range(word, key, 0, 0xffff)
    words[key] = word
  }
  return { number, name: slotName(name), settings: words }
}

function slotList(value: unknown, read: (value: unknown) => Slot): Slot[] {
  if (!Array.isArray(value) || value.length > 7) throw Error('Expected up to seven slots')
  const slots = value.map(read)
  if (new Set(slots.map((slot) => slot.number)).size !== slots.length) throw Error('Duplicate slot number')
  return slots
}

/** Read the fuji-slots file exported by alistair.sh/fuji. No camera access. */
export function parseBackup(text: string | Uint8Array): Backup {
  const doc = parseJSON(text)
  object(doc, ['kind', 'model', 'slots'])
  if (doc.kind !== 'fuji-slots') throw Error('Expected a fuji-slots backup')
  return { kind: 'fuji-slots', model: modelName(doc.model), slots: slotList(doc.slots, readSlot) }
}

/** Validate at the point of export, including settings changed by an editor. */
export function stringifyBackup(backup: Backup): string {
  return JSON.stringify(parseBackup(encodeJSON(backup)), null, 2)
}

/** Project a slot into a portable look. Retain the original for exact slot recovery. */
export function slotToArchive(
  slot: Slot,
  options: ConversionOptions = {}
): { archive: Archive; losses: string[] } {
  const { name, settings } = readSlot(parseJSON(encodeJSON(slot)))
  const losses: string[] = []
  const archive = decodeWords(name, settings, losses)
  checkLosses(losses, options)
  return { archive, losses }
}

/** Convert an archive to a slot file entry. Specify an ASCII name if the original won't fit. */
export function archiveToSlot(
  archive: Archive,
  number: number,
  options: ConversionOptions & { name?: string } = {}
): { slot: Slot; losses: string[] } {
  const doc = parseArchive(encodeJSON(archive))
  const losses: string[] = []
  const name = options.name === undefined ? doc.recipe.name : options.name
  if (name !== doc.recipe.name) losses.push('name replaced for fuji-slots')
  if (doc.recipe.why) losses.push('why has no slot field')
  const slot = readSlot({ number, name, settings: encodeWords(doc) })
  checkLosses(losses, options)
  return { slot, losses }
}

/**
 * Generate the local Swift CLI's SlotBackup JSON for offline inspection with
 * fuji recipe-archive from-slot. The timestamp is conversion time. No serial
 * or firmware is invented, so this cannot stand in for a camera-bound restore.
 */
export function toCLIBackup(backup: Backup): string {
  const doc = parseBackup(encodeJSON(backup))
  if (!doc.slots.length) throw Error('The CLI requires at least one slot')
  const slots = doc.slots.map(({ number: slot, name, settings }) => {
    const props = Object.entries(settings).map(([key, word]) => {
      const id = parseInt(key, 16)
      if (id > 0xd1a4) throw Error('Cannot export a non-slot property to the CLI')
      const digits = word.toString(16).padStart(4, '0')
      return { id, hex: digits.slice(2) + digits.slice(0, 2) }
    })
    return { slot, name, props }
  })
  return JSON.stringify({ model: doc.model, at: new Date().toISOString(), slots }, null, 2)
}

/**
 * Import Swift CLI slot words. Keep the original backup for camera-bound
 * recovery. Its timestamp is returned separately. Serial and firmware never
 * travel into the shareable backup.
 */
export function fromCLIBackup(
  text: string | Uint8Array,
  options: ConversionOptions = {}
): { backup: Backup; at: string; losses: string[] } {
  const doc = parseJSON(text)
  object(doc, ['model', 'at', 'slots'], ['serial', 'firmware'])
  const losses: string[] = []
  if (typeof doc.at !== 'string') throw Error('Expected a backup timestamp')
  for (const field of ['serial', 'firmware']) {
    if (!Object.hasOwn(doc, field)) continue
    if (typeof doc[field] !== 'string') throw Error('Invalid CLI backup metadata')
    losses.push(field + ' excluded from fuji-slots')
  }
  const slots = slotList(doc.slots, (value) => {
    object(value, ['slot', 'name', 'props'])
    const { slot, name, props } = value
    range(slot, 'slot', 1, 7)
    if (!Array.isArray(props) || props.length > 23) throw Error('Expected slot property list')
    const words: Record<string, number> = {}
    const seen = new Set<number>()
    for (const prop of props) {
      object(prop, ['id', 'hex'])
      const { id, hex } = prop
      range(id, 'slot property', 0xd18e, 0xd1a4)
      if (seen.has(id)) throw Error('Duplicate CLI slot property')
      seen.add(id)
      if (typeof hex !== 'string' || !/^[0-9a-fA-F]{4}$/.test(hex))
        throw Error('Expected a two-byte property')
      const key = id.toString(16)
      if (id < 0xd190) losses.push('C' + slot + ' ' + key + ' has no fuji-slots field')
      else words[key] = parseInt(hex.slice(2) + hex.slice(0, 2), 16)
    }
    return { number: slot, name: slotName(name), settings: words }
  })
  if (!slots.length) throw Error('The CLI requires at least one slot')
  const backup: Backup = { kind: 'fuji-slots', model: modelName(doc.model), slots }
  checkLosses(losses, options)
  return { backup, at: doc.at, losses }
}
