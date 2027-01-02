// Pure ranked-ballot model shared by keyboard, mouse drag and touch drag.
//
// A ballot is an array with one entry per rank slot (index 0 = rank 1). Each
// entry is an answer id string or null. Every interaction produces a new
// ballot through these helpers, so the visible cards and the submitted hidden
// inputs are always rendered from the same single ordering.

export function emptyBallot(slotCount) {
  return Array.from({ length: Math.max(0, slotCount) }, () => null)
}

// Build a ballot from submitted/hidden input values (e.g. after a reconnect or
// a Turbo cache restore). Unknown ids, duplicates and extra values are dropped
// so the result is always a valid single ordering.
export function ballotFromValues(values, slotCount, validIds) {
  const valid = new Set((validIds || []).map(String))
  const seen = new Set()
  const ballot = emptyBallot(slotCount)
  for (let i = 0; i < ballot.length; i++) {
    const id = values[i] == null ? "" : String(values[i])
    if (id === "" || !valid.has(id) || seen.has(id)) continue
    seen.add(id)
    ballot[i] = id
  }
  return ballot
}

export function slotIndexOf(ballot, answerId) {
  return ballot.indexOf(String(answerId))
}

// Put answerId into slotIndex.
// - From the pool into an empty slot: it is placed.
// - From the pool into a filled slot: the previous occupant returns to the pool.
// - From another slot into a filled slot: the two answers swap.
export function placeAnswer(ballot, answerId, slotIndex) {
  const next = ballot.slice()
  if (slotIndex < 0 || slotIndex >= next.length || answerId == null) return next
  const id = String(answerId)
  const fromIndex = next.indexOf(id)
  if (fromIndex === slotIndex) return next

  const occupant = next[slotIndex]
  if (fromIndex !== -1) next[fromIndex] = occupant
  next[slotIndex] = id
  return next
}

export function removeAnswer(ballot, answerId) {
  const id = String(answerId)
  return ballot.map(entry => (entry === id ? null : entry))
}

// Answers not on the ballot, in their original order.
export function unrankedAnswers(ballot, answerOrder) {
  const ranked = new Set(ballot.filter(Boolean))
  return answerOrder.map(String).filter(id => !ranked.has(id))
}

// "no-choices": there is nothing this player can rank.
// "empty":      answers exist but none are ranked yet.
// "partial":    some, but not all, required ranks are filled.
// "complete":   every required rank is filled.
export function ballotStatus(ballot, totalAnswers) {
  const required = Math.min(ballot.length, totalAnswers)
  if (required === 0) return "no-choices"
  const filled = ballot.filter(Boolean).length
  if (filled === 0) return "empty"
  return filled >= required ? "complete" : "partial"
}

// Submitted ranks, as { "1": id, ... } for filled slots only.
export function submittedRankings(ballot) {
  const rankings = {}
  ballot.forEach((id, i) => { if (id) rankings[String(i + 1)] = id })
  return rankings
}
