export function shouldDedupeNavigate(url, lastUrl, lastAt, now, thresholdMs) {
  return url === lastUrl && now - lastAt < thresholdMs
}

let lastUrl = null
let lastAt = 0

// A stream and a recovery check may request the same visit in either order.
export function visitPhase(url) {
  const now = Date.now()
  if (shouldDedupeNavigate(url, lastUrl, lastAt, now, 1000)) return
  lastUrl = url
  lastAt = now
  Turbo.visit(url)
}
