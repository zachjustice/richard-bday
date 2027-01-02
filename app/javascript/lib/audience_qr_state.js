// Per-room dismissal state for the audience QR card.
//
// sessionStorage keeps the choice across page loads, but it can be missing
// or throw (sandboxed iframes, privacy modes, quota). An in-memory map always
// records the latest choice for this page, so dismiss/restore keeps working
// per room even when storage is unavailable.
const memory = new Map()

export function dismissalKey(roomCode) {
  return `audience_qr_dismissed_${roomCode}`
}

function defaultStorage() {
  try {
    return globalThis.sessionStorage ?? null
  } catch {
    return null
  }
}

export function isDismissed(roomCode, storage = defaultStorage()) {
  const key = dismissalKey(roomCode)
  if (memory.has(key)) return memory.get(key)
  try {
    return storage?.getItem(key) === "1"
  } catch {
    return false
  }
}

export function setDismissed(roomCode, dismissed, storage = defaultStorage()) {
  const key = dismissalKey(roomCode)
  memory.set(key, dismissed)
  try {
    if (dismissed) {
      storage?.setItem(key, "1")
    } else {
      storage?.removeItem(key)
    }
  } catch {
    // Storage unavailable: the in-memory state still applies to this page.
  }
}

export function resetDismissalMemory() {
  memory.clear()
}
