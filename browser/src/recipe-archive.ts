import { encodeJSON, object, parseJSON, range } from './recipe-json.js'
import { isMono } from './protocol.js'

// Slot property words (Sources/FujiKit/FujiCodes.swift, SlotEncoder.swift).
// Slot encodings differ from the live controls and from RAW conversion.
const films = {
  Provia: 1,
  Velvia: 2,
  Astia: 3,
  'Pro Neg Hi': 4,
  'Pro Neg Std': 5,
  Monochrome: 6,
  'Monochrome+Ye': 7,
  'Monochrome+R': 8,
  'Monochrome+G': 9,
  Sepia: 10,
  'Classic Chrome': 11,
  Acros: 12,
  'Acros+Ye': 13,
  'Acros+R': 14,
  'Acros+G': 15,
  Eterna: 16,
  'Classic Neg': 17,
  'Eterna Bleach Bypass': 18,
  'Nostalgic Neg': 19,
  'Reala Ace': 20,
}
const balance = {
  Auto: 2,
  Daylight: 4,
  Incandescent: 6,
  'Fluorescent 1': 0x8001,
  'Fluorescent 2': 0x8002,
  'Fluorescent 3': 0x8003,
  Shade: 0x8006,
  Kelvin: 0x8007,
  'Auto Ambience': 0x8021,
}
const overrides = { Underwater: 8, 'Auto White Priority': 0x8020 }
const grain = { Off: 1, 'Weak Small': 2, 'Strong Small': 3, 'Weak Large': 4, 'Strong Large': 5 }
const effect = { Off: 1, Weak: 2, Strong: 3 }
const dr = { DR100: 100, DR200: 200, DR400: 400 }
const priority = { Off: 0, Weak: 1, Strong: 2, Auto: 0x8000 }
const noise = [0x8000, 0x7000, 0x4000, 0x3000, 0x2000, 0x1000, 0x0000, 0x6000, 0x5000]
const format = 'fujikit.recipe-archive.v2'

export interface Recipe {
  name: string
  film_sim: keyof typeof films
  grain: keyof typeof grain
  color_chrome: keyof typeof effect
  color_chrome_fx_blue: keyof typeof effect
  white_balance: keyof typeof balance
  kelvin: number
  wb_shift_r: number
  wb_shift_b: number
  dynamic_range: keyof typeof dr
  highlight: number
  shadow: number
  color: number
  sharpness: number
  noise_reduction: number
  clarity: number
  why: string
}
export interface Extras {
  white_balance?: keyof typeof overrides
  dynamic_range?: 'Auto'
  smooth_skin?: keyof typeof effect
  d_range_priority?: keyof typeof priority
  mono_wc?: number
  mono_mg?: number
}
export interface Archive {
  format: typeof format
  recipe: Recipe
  extras: Extras
}

const enums = {
  film_sim: films,
  grain,
  color_chrome: effect,
  color_chrome_fx_blue: effect,
  white_balance: balance,
  dynamic_range: dr,
}
const numbers = {
  wb_shift_r: [-9, 9],
  wb_shift_b: [-9, 9],
  highlight: [-2, 4, 0.5],
  shadow: [-2, 4, 0.5],
  color: [-4, 4],
  sharpness: [-4, 4],
  noise_reduction: [-4, 4],
  clarity: [-5, 5],
} as const
const recipeKeys = ['name', 'why', 'kelvin', ...Object.keys(enums), ...Object.keys(numbers)]

function choice(value: unknown, key: string, table: object) {
  if (typeof value !== 'string' || !Object.hasOwn(table, value)) throw Error('Invalid ' + key)
}

/** Decode the original UTF-8 bytes or text, before another parser can hide duplicates. */
export function parseArchive(input: string | Uint8Array): Archive {
  return checkedArchive(parseJSON(input))
}

/** Lift one Recipe Exchange v1 look or an ordered pack into portable archives. */
export function parseRecipes(input: string | Uint8Array): Archive[] {
  const value = parseJSON(input)
  const recipes = Array.isArray(value) ? value : [value]
  if (!recipes.length || recipes.length > 7) throw Error('Expected one to seven recipes')
  return recipes.map((recipe) => {
    object(
      recipe,
      recipeKeys.filter((key) => key !== 'why'),
      ['why']
    )
    return checkedArchive({ format, recipe: { why: '', ...recipe }, extras: {} })
  })
}

function checkedArchive(doc: unknown): Archive {
  object(doc, ['format', 'recipe', 'extras'])
  const { recipe: r, extras: x } = doc
  if (doc.format !== format) throw Error('Expected a FujiKit Recipe Archive v2')
  object(r, recipeKeys)
  if (typeof r.name !== 'string' || typeof r.why !== 'string') throw Error('Expected name and why strings')
  for (const [key, table] of Object.entries(enums)) choice(r[key], key, table)
  for (const [key, [min, max, step]] of Object.entries(numbers)) range(r[key], key, min, max, step)
  if (r.white_balance === 'Kelvin' || r.kelvin !== 0) range(r.kelvin, 'kelvin', 2500, 10000, 10)
  object(x, [], ['white_balance', 'dynamic_range', 'smooth_skin', 'd_range_priority', 'mono_wc', 'mono_mg'])
  if (Object.hasOwn(x, 'white_balance')) {
    choice(x.white_balance, 'white_balance', overrides)
    if (r.white_balance !== 'Auto') throw Error('White balance override requires Auto')
  }
  if (Object.hasOwn(x, 'dynamic_range') && (x.dynamic_range !== 'Auto' || r.dynamic_range !== 'DR100')) {
    throw Error('Dynamic range override requires Auto over DR100')
  }
  if (Object.hasOwn(x, 'smooth_skin')) choice(x.smooth_skin, 'smooth_skin', effect)
  if (Object.hasOwn(x, 'd_range_priority')) choice(x.d_range_priority, 'd_range_priority', priority)
  for (const key of ['mono_wc', 'mono_mg']) if (Object.hasOwn(x, key)) range(x[key], key, -18, 18)
  return { format, recipe: r as unknown as Recipe, extras: x as Extras }
}

export function stringifyArchive(archive: Archive): string {
  const text = encodeJSON(archive)
  parseArchive(text)
  return text
}

// Even when another mode hides a field, preserve it in the portable
// document. The camera writer applies model and mode-specific gates later.
export function encodeWords({ recipe: r, extras: x }: Archive): Record<string, number> {
  const word = (value: number) => value & 0xffff
  const tenths = (value: number) => word(value * 10)
  const words: Record<string, number> = {
    d190: x.dynamic_range === 'Auto' ? 0 : dr[r.dynamic_range],
    d192: films[r.film_sim],
    d195: grain[r.grain],
    d196: effect[r.color_chrome],
    d197: effect[r.color_chrome_fx_blue],
    d199: x.white_balance === undefined ? balance[r.white_balance] : overrides[x.white_balance],
    d19a: word(r.wb_shift_r),
    d19b: word(r.wb_shift_b),
    d19d: tenths(r.highlight),
    d19e: tenths(r.shadow),
    d19f: tenths(r.color),
    d1a0: tenths(r.sharpness),
    d1a1: noise[r.noise_reduction + 4],
    d1a2: tenths(r.clarity),
  }
  if (x.d_range_priority !== undefined) words.d191 = priority[x.d_range_priority]
  if (x.mono_wc !== undefined) words.d193 = tenths(x.mono_wc)
  if (x.mono_mg !== undefined) words.d194 = tenths(x.mono_mg)
  if (x.smooth_skin !== undefined) words.d198 = effect[x.smooth_skin]
  if (r.kelvin !== 0) words.d19c = r.kelvin
  return words
}

function label<T extends Record<string, number>>(table: T, value: number, key: string): keyof T {
  const match = Object.keys(table).find((name) => table[name] === value)
  if (match === undefined) throw Error('Missing or unsupported ' + key)
  return match
}

export function decodeWords(
  name: string,
  words: Readonly<Record<string, number>>,
  losses: string[]
): Archive {
  const x: Extras = {}
  const film = label(films, words.d192, 'film_sim')
  const mono = isMono(words.d192)
  function read(code: string, neutral?: number) {
    if (Object.hasOwn(words, code)) return words[code]
    if (neutral === undefined || !mono) throw Error('Missing required slot property ' + code)
    losses.push(code + ' absent under monochrome, using neutral')
    return neutral
  }
  function dial(code: string, scale = 10, neutral?: number) {
    const value = read(code, neutral)
    return (value >= 0x8000 ? value - 0x10000 : value) / scale
  }
  for (const code of Object.keys(words)) {
    if (code > 'd1a2') losses.push(code + ' has no portable recipe field')
  }
  if (words.d193 !== undefined) x.mono_wc = dial('d193')
  if (words.d194 !== undefined) x.mono_mg = dial('d194')
  if (words.d191 !== undefined) x.d_range_priority = label(priority, words.d191, 'd_range_priority')
  if (words.d198 !== undefined) x.smooth_skin = label(effect, words.d198, 'smooth_skin')
  if (words.d199 === overrides.Underwater || words.d199 === overrides['Auto White Priority']) {
    x.white_balance = label(overrides, words.d199, 'white_balance')
  }
  if (words.d190 === 0 || words.d190 === 0xffff) x.dynamic_range = 'Auto'
  if (words.d190 === 0xffff) losses.push('dynamic_range 0xffff becomes Auto and may reflect active priority')
  if (words.d19c === 0 && words.d199 !== balance.Kelvin)
    losses.push('kelvin 0 becomes an unspecified temperature')
  const grainOff = words.d195 === 6 || words.d195 === 7
  if (grainOff) losses.push('grain_size retained by camera while Off has no portable field')
  const nr = noise.indexOf(words.d1a1)
  if (nr < 0) throw Error('Missing or unsupported noise_reduction')
  const recipe: Recipe = {
    name,
    why: '',
    film_sim: film,
    grain: grainOff ? 'Off' : label(grain, words.d195, 'grain'),
    color_chrome: label(effect, read('d196', 1), 'color_chrome'),
    color_chrome_fx_blue: label(effect, read('d197', 1), 'color_chrome_fx_blue'),
    white_balance: x.white_balance ? 'Auto' : label(balance, words.d199, 'white_balance'),
    kelvin: words.d19c ?? 0,
    wb_shift_r: dial('d19a', 1, 0),
    wb_shift_b: dial('d19b', 1, 0),
    dynamic_range: x.dynamic_range ? 'DR100' : label(dr, words.d190, 'dynamic_range'),
    highlight: dial('d19d'),
    shadow: dial('d19e'),
    color: dial('d19f', 10, 0),
    sharpness: dial('d1a0'),
    noise_reduction: nr - 4,
    clarity: dial('d1a2'),
  }
  return parseArchive(encodeJSON({ format, recipe, extras: x }))
}
