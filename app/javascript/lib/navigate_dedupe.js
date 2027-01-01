export function shouldDedupeNavigate(url, lastUrl, lastAt, now, thresholdMs) {
  return url === lastUrl && now - lastAt < thresholdMs
}

export const DEDUPE_WINDOW_MS = 1000

export function initialNavigationState() {
  return { roomId: null, version: -1, lastUrl: null, lastVersion: null, lastAt: 0 }
}

function isVersioned(request) {
  return Number.isInteger(request.version) && request.roomId != null
}

// Record the phase version a page was rendered at. Versions only grow
// within a room, so an older value never lowers what is already known.
export function notePhaseVersionState(state, roomId, version) {
  if (roomId == null || !Number.isInteger(version)) return state
  if (state.roomId !== roomId) return { ...state, roomId, version }
  return { ...state, version: Math.max(state.version, version) }
}

// Decide whether a navigation request should be visited.
//
// request.source:
//   "broadcast" - a nav-updates stream message. It must name a newer phase
//                 than the client already knows, so a late message for the
//                 current or an earlier phase is ignored.
//   "check"     - a check_navigation reply. It is computed for this user, so
//                 it may redirect within the known phase but never to an
//                 older one.
//   anything else, or no version: a direct reply to the user's own action,
//                 always followed (subject to the duplicate window).
//
// A stream and a recovery check may request the same visit in either order,
// so a repeat of the same URL and version within the window is dropped. The
// same URL with a newer version is a new phase (Counting Votes and Round
// Complete share a URL) and is visited.
export function navigationDecision(request, state, now, thresholdMs = DEDUPE_WINDOW_MS) {
  let next = { ...state }
  const versioned = isVersioned(request)

  if (versioned) {
    if (next.roomId !== request.roomId) next = { ...initialNavigationState(), roomId: request.roomId }
    const stale = request.source === "broadcast" ?
      request.version <= next.version :
      request.version < next.version
    if (stale) return { visit: false, state: next }
    next.version = Math.max(next.version, request.version)
  }

  const sameVersion = !versioned || next.lastVersion == null || next.lastVersion === request.version
  if (sameVersion && shouldDedupeNavigate(request.url, next.lastUrl, next.lastAt, now, thresholdMs)) {
    return { visit: false, state: next }
  }

  next.lastUrl = request.url
  next.lastAt = now
  next.lastVersion = versioned ? request.version : null
  return { visit: true, state: next }
}

let state = initialNavigationState()

export function notePhaseVersion(roomId, version) {
  state = notePhaseVersionState(state, roomId, version)
}

export function currentNavigationState() {
  return { ...state }
}

export function resetNavigationState() {
  state = initialNavigationState()
}

// Visit a phase destination unless it is stale or a duplicate. Returns true
// when a visit was started.
export function visitPhase(url, { source = "direct", roomId = null, version = null } = {}) {
  const decision = navigationDecision({ url, source, roomId, version }, state, Date.now())
  state = decision.state
  if (decision.visit) Turbo.visit(url)
  return decision.visit
}

export function parseVersion(value) {
  if (value == null || value === "") return null
  const number = Number(value)
  return Number.isInteger(number) ? number : null
}
