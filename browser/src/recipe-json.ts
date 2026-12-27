// The same lexical contract as FujiKit Recipe Exchange. Keep this small and
// browser-native. The shared archive corpus is also run against this reader.
const maxBytes = 1_048_576

export function parseJSON(input: string | Uint8Array): unknown {
  if (input.length > maxBytes) throw Error('JSON exceeds 1 MiB')
  const text =
    typeof input === 'string'
      ? input
      : new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(input)
  if (new TextEncoder().encode(text).length > maxBytes) throw Error('JSON exceeds 1 MiB')

  // Count object members before JSON.parse can collapse duplicate (even escaped)
  // keys. Check numbers before Number() can round an invalid step to a valid one.
  let members = 0,
    depth = 0,
    quoted = false
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (quoted && c === '\\') {
      i++
      continue
    }
    if (c === '"') {
      quoted = !quoted
      continue
    }
    if (quoted) continue
    if (c === ':') members++
    if ((c === '{' || c === '[') && ++depth > 5) throw Error('JSON nesting limit exceeded')
    if (c === '}' || c === ']') depth--
    if (c === '-' || (c >= '0' && c <= '9')) {
      const start = i
      while (i + 1 < text.length && /[0-9.Ee+-]/.test(text[i + 1])) i++
      if (!/^-?\d+(?:\.[05]0*)?$/.test(text.slice(start, i + 1)))
        throw Error('Invalid numeric step or exponent')
    }
  }

  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    throw Error('Invalid JSON')
  }
  function visit(value: unknown) {
    if (typeof value === 'string' && /[\ud800-\udfff]/u.test(value)) throw Error('Invalid Unicode')
    if (!value || typeof value !== 'object') return
    if (!Array.isArray(value)) members -= Object.keys(value).length
    for (const child of Object.values(value)) visit(child)
  }
  visit(parsed)
  if (members !== 0) throw Error('Duplicate JSON key')
  return parsed
}

// Reject silent loss when an app passes modified in-memory values for export.
export function encodeJSON(value: unknown): string {
  return JSON.stringify(value, (_, item) => {
    if (['undefined', 'function', 'symbol'].includes(typeof item)) throw Error('Omit unset fields explicitly')
    if (item && typeof item === 'object' && !Array.isArray(item)) {
      // In particular, accepting an upstream Map as a record would silently
      // serialize every saved setting as {}.
      const proto = Object.getPrototypeOf(item)
      if (proto !== null && proto !== Object.prototype) throw Error('Expected a plain JSON record')
    }
    return item
  })
}

export function object(
  value: unknown,
  required: string[],
  optional: string[] = []
): asserts value is Record<string, unknown> {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) throw Error('Expected JSON object')
  for (const key of required) {
    if (!Object.hasOwn(value, key)) throw Error('Missing field ' + key)
  }
  for (const key of Object.keys(value)) {
    if (!required.includes(key) && !optional.includes(key)) throw Error('Unknown JSON field')
  }
}

export function range(
  value: unknown,
  key: string,
  min: number,
  max: number,
  step = 1
): asserts value is number {
  if (
    typeof value !== 'number' ||
    !Number.isFinite(value) ||
    value < min ||
    value > max ||
    value % step !== 0
  ) {
    throw Error('Invalid ' + key + ' value or step')
  }
}
