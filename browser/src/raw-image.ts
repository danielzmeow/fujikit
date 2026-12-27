// Same RAF header offsets, upload object and batch bounds as FujiRawConverter / DevelopBatch.
export const maxRafBytes = 512 * 1024 * 1024
const maxJpegBytes = 256 * 1024 * 1024
const maxPixels = 180_000_000

export function checkRaf(raw: Uint8Array, model: string, simulated: boolean): void {
  if (
    !(raw instanceof Uint8Array) ||
    raw.length < 60 ||
    raw.length > maxRafBytes ||
    String.fromCharCode(...raw.subarray(0, 15)) !== 'FUJIFILMCCD-RAW'
  ) {
    throw new Error('Expected a Fujifilm RAF of at most 512 MiB')
  }
  const source = String.fromCharCode(...raw.subarray(28, 60))
    .split('\0', 1)[0]
    .trim()
  if (source.toUpperCase() !== model.toUpperCase()) throw new Error('RAF and camera models differ')
  // Header-only fixtures must never reach USB. Check the X100VI section bounds before
  // upload, without interpreting the compressed or uncompressed sensor pixels.
  if (simulated) return
  const bad = () => new Error('Missing or truncated X100VI RAF payload. Nothing was uploaded.')
  if (raw.length < 108 || raw[15] !== 32) throw bad()
  const header = new DataView(raw.buffer, raw.byteOffset, 108)
  let next = 108
  for (const field of [84, 92, 100]) {
    const start = header.getUint32(field)
    const length = header.getUint32(field + 4)
    if (start < next || length < 4 || start + length > raw.length) throw bad()
    if (field === 84 && (raw[start] !== 0xff || raw[start + 1] !== 0xd8)) throw bad()
    next = start + length
  }
  if (typeof createImageBitmap !== 'function')
    throw new Error('Browser JPEG decoding is required for USB development')
}

// ObjectInfo for the temporary RAF, including a 13-unit UTF-16LE name + three empty strings.
export function rafInfo(length: number): Uint8Array {
  const bytes = new Uint8Array(82)
  const fields = new DataView(bytes.buffer)
  fields.setUint16(4, 0xf802, true)
  fields.setUint32(8, length, true)
  const name = 'FUP_FILE.dat'
  bytes[52] = name.length + 1
  for (let i = 0; i < name.length; ++i) fields.setUint16(53 + i * 2, name.charCodeAt(i), true)
  return bytes
}

// Bound the frame before asking the browser to decode. Only synthetic transports may
// run the structural check alone in Node, where createImageBitmap is unavailable.
export async function checkJpeg(bytes: Uint8Array, simulated: boolean): Promise<void> {
  const bad = () => new Error('Invalid, oversized or incomplete camera JPEG')
  if (
    bytes.length > maxJpegBytes ||
    bytes[0] !== 0xff ||
    bytes[1] !== 0xd8 ||
    bytes.at(-2) !== 0xff ||
    bytes.at(-1) !== 0xd9
  )
    throw bad()
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.length)
  let frame = false
  let scan = false
  let offset = 2
  while (offset < bytes.length - 2) {
    if (bytes[offset++] !== 0xff) throw bad()
    while (bytes[offset] === 0xff) offset++
    const marker = bytes[offset++]
    if (offset + 2 > bytes.length) throw bad()
    const size = view.getUint16(offset)
    if (size < 2 || offset + size > bytes.length - 2) throw bad()
    if (marker === 0xc0 || marker === 0xc1 || marker === 0xc2) {
      if (frame || size < 11 || size !== 8 + 3 * bytes[offset + 7]) throw bad()
      const area = view.getUint16(offset + 3) * view.getUint16(offset + 5)
      if (!area || area > maxPixels) throw bad()
      frame = true
    }
    if (marker === 0xda) {
      if (!frame || size < 8 || size !== 6 + 2 * bytes[offset + 2] || offset + size >= bytes.length - 2)
        throw bad()
      scan = true
      break
    }
    offset += size
  }
  if (!scan) throw bad()
  if (simulated && typeof createImageBitmap !== 'function') return
  const blob = new Blob([new Uint8Array(bytes)], { type: 'image/jpeg' })
  const bitmap = await createImageBitmap(blob, { resizeWidth: 16, resizeHeight: 16 })
  bitmap.close()
}
