// Phase-aware rules shared by the host roster and the roaming avatars, so a
// late or stale update can only show completion and awards that belong to
// the phase on screen.

// The player status that means "done with this phase", for phases that
// track completion.
const DONE_STATUS = { Answering: "Answered", Voting: "Voted" }

const CREDITS_PHASES = ["FinalResults", "Credits"]

export const MOVE_TO_END_DELAY_MS = 700

// "done" (checkmark), "pending" ("...") or null (no badge) for a player's
// status in the given room phase. A status left over from another phase
// (e.g. "Voted" after the next round starts) never counts as done.
export function statusBadgeFor(phase, status) {
  const done = DONE_STATUS[phase]
  if (!done) return null
  return status === done ? "done" : "pending"
}

// True when a status change should celebrate: the player just finished the
// phase that is currently on screen.
export function isCompletionFor(phase, status, previousStatus) {
  return statusBadgeFor(phase, status) === "done" && status !== previousStatus
}

// Keeps only the accolade tags that apply in the given phase: credits tags
// (podium, superlatives) after the game, round awards (crown, party hat)
// otherwise. Mirrors Game#accolade_for so a stale tag cannot outlive its phase.
// `creditsTags` is CREDITS_TAGS from lib/accolade_tags (passed in so this
// module has no imports and runs directly under Deno).
export function accoladeForPhase(accolade, phase, creditsTags) {
  const tokens = String(accolade || "").split(" ").filter(Boolean)
  const credits = CREDITS_PHASES.includes(phase)
  return tokens.filter(t => creditsTags.includes(t) === credits).join(" ")
}

export function isCelebrationPhase(phase) {
  return phase === "FinalResults"
}

// Index at which a pending roster item belongs: before the first completed
// item, so players still working stay ahead of players who are done.
// `completedFlags` lists the other items in DOM order.
export function pendingInsertionIndex(completedFlags) {
  const index = completedFlags.indexOf(true)
  return index === -1 ? completedFlags.length : index
}
