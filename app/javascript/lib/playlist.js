// Wraps a playlist position so stepping before the first song selects the
// last one and stepping past the last selects the first. Returns null when the
// playlist is empty or not loaded yet, so callers can skip playback safely.
export function wrapIndex(index, length) {
  if (!Number.isInteger(length) || length <= 0) return null
  if (!Number.isFinite(index)) return 0
  return ((Math.trunc(index) % length) + length) % length
}
