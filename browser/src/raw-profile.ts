import { isMono, type Settings } from './protocol.js'

// X100VI full D185 layout, following Sources/FujiKit/RawConv/{D185Profile,RenderSettings}.swift.
// Keep fields as signed 32-bit LE. Slot codes for WB and NR stay unsigned, even at 0x8000.
// Indices use the FilmKit convention. Index zero is inside the header and must never be written.
const field = (index: number) => 509 + index * 4
const signed = (bits: number) => (bits << 16) >> 16

/** Patch a fresh copy of the as-shot conversion profile for each independently validated look. */
export function patchRawProfile(base: Uint8Array, s: Settings) {
  const profile = new Uint8Array(base)
  const view = new DataView(profile.buffer)
  const get = (index: number) => view.getInt32(field(index), true)
  const set = (index: number, value: number) => view.setInt32(field(index), value, true)
  if (
    profile.length !== 625 ||
    view.getUint16(0, true) !== 29 ||
    profile[2] < 2 ||
    3 + 2 * profile[2] > 509 ||
    get(8) < 1 ||
    get(8) > 20 ||
    ![100, 200, 400].includes(get(6))
  ) {
    throw new Error('Unsupported X100VI D185 profile. Stopping before render.')
  }
  const notes: string[] = []
  const original = get(8)
  const film = s.d192 ?? original
  const mono = isMono(film)
  if (Object.keys(s).length) set(1, 2) // Use requested profile
  set(2, 7) // JPEG
  if (s.d192 !== undefined) set(8, film)
  if (s.d191 === 0x8000)
    notes.push('Auto D-Range Priority is unavailable for conversion. Kept the shot value.')
  else if (s.d191 !== undefined) set(7, s.d191)
  if (get(7) !== 0) {
    if (s.d190 !== undefined || s.d19d !== undefined || s.d19e !== undefined) {
      notes.push('D-Range Priority controls DR, highlights and shadows. Skipped those adjustments.')
    }
  } else {
    if (s.d190 === 0 || s.d190 === 0xffff) notes.push('Auto DR uses the shot dynamic range.')
    else if (s.d190 !== undefined) {
      if (s.d190 > get(6)) notes.push(`DR${s.d190} exceeds the shot range. Kept DR${get(6)}.`)
      else set(6, s.d190)
    }
    if (s.d19d !== undefined) set(16, signed(s.d19d))
    if (s.d19e !== undefined) set(17, signed(s.d19e))
  }
  if (s.d195 !== undefined) set(9, s.d195 >= 6 ? 1 : s.d195)
  if (s.d198 !== undefined) set(24, s.d198)
  if (s.d199 !== undefined || s.d19c) {
    const wb = s.d199 ?? 0x8007
    set(11, 2)
    set(12, wb)
    if (wb === 0x8007) set(15, s.d19c)
    else if (s.d19c) notes.push('Temperature is inactive outside Kelvin white balance.')
  }
  if (mono) {
    if (!isMono(original)) set(18, 0)
    if ([s.d196, s.d197, s.d19a, s.d19b, s.d19f].some((v) => v !== undefined)) {
      notes.push('Monochrome skips Color Chrome, FX Blue, white balance shifts and color.')
    }
  } else {
    if (s.d196 !== undefined) set(10, s.d196)
    if (s.d197 !== undefined) set(25, s.d197)
    if (s.d19a !== undefined) set(13, signed(s.d19a))
    if (s.d19b !== undefined) set(14, signed(s.d19b))
    if (s.d19f !== undefined) set(18, signed(s.d19f))
  }
  if (mono && film !== 10) {
    if (s.d193 !== undefined) set(23, signed(s.d193))
    if (s.d194 !== undefined) set(26, signed(s.d194))
    if (s.d193 || s.d194) notes.push('B&W toning scale is experimental.')
  } else if (s.d193 || s.d194) notes.push('B&W toning is inactive for this simulation.')
  if (s.d1a0 !== undefined) set(19, signed(s.d1a0))
  if (s.d1a1 !== undefined) set(20, s.d1a1)
  if (s.d1a2 !== undefined) set(27, signed(s.d1a2))
  return { profile, notes }
}
