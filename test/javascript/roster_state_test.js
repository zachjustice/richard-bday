import { assertEquals } from "https://deno.land/std/assert/mod.ts"
import {
  statusBadgeFor, isCompletionFor, accoladeForPhase, isCelebrationPhase, pendingInsertionIndex
} from "../../app/javascript/lib/roster_state.js"
import { CREDITS_TAGS } from "../../app/javascript/lib/accolade_tags.js"

Deno.test("a checkmark shows only for the current phase's completion", () => {
  assertEquals(statusBadgeFor("Answering", "Answered"), "done")
  assertEquals(statusBadgeFor("Voting", "Voted"), "done")
  assertEquals(statusBadgeFor("Answering", "Answering"), "pending")
  assertEquals(statusBadgeFor("Voting", "Voting"), "pending")
})

Deno.test("a previous phase's completion never shows a checkmark", () => {
  // A late "Voted" arriving after the next round has started.
  assertEquals(statusBadgeFor("Answering", "Voted"), "pending")
  // An "Answered" left over once voting has started.
  assertEquals(statusBadgeFor("Voting", "Answered"), "pending")
})

Deno.test("phases without completion show no badge", () => {
  for (const phase of ["", "WaitingRoom", "StorySelection", "Results", "FinalResults", "Credits"]) {
    assertEquals(statusBadgeFor(phase, "Voted"), null)
    assertEquals(statusBadgeFor(phase, "Answered"), null)
  }
})

Deno.test("only a fresh completion of the current phase celebrates", () => {
  assertEquals(isCompletionFor("Voting", "Voted", "Voting"), true)
  assertEquals(isCompletionFor("Voting", "Voted", "Voted"), false)
  assertEquals(isCompletionFor("Answering", "Voted", "Answering"), false)
  assertEquals(isCompletionFor("Results", "Voted", "Voting"), false)
})

Deno.test("round awards do not show during the credits", () => {
  assertEquals(accoladeForPhase("winner audience_favorite", "FinalResults", CREDITS_TAGS), "")
  assertEquals(accoladeForPhase("winner podium_1st", "Credits", CREDITS_TAGS), "podium_1st")
})

Deno.test("credits awards do not show outside the credits", () => {
  assertEquals(accoladeForPhase("podium_1st naughty", "Answering", CREDITS_TAGS), "")
  assertEquals(accoladeForPhase("winner podium_2nd", "Results", CREDITS_TAGS), "winner")
  assertEquals(accoladeForPhase("winner audience_favorite", "Voting", CREDITS_TAGS), "winner audience_favorite")
  assertEquals(accoladeForPhase("", "Voting", CREDITS_TAGS), "")
  assertEquals(accoladeForPhase(undefined, "Credits", CREDITS_TAGS), "")
})

Deno.test("fireworks belong to FinalResults only", () => {
  assertEquals(isCelebrationPhase("FinalResults"), true)
  for (const phase of ["Credits", "Results", "Answering", "WaitingRoom", ""]) {
    assertEquals(isCelebrationPhase(phase), false)
  }
})

Deno.test("a pending player goes ahead of the first completed player", () => {
  assertEquals(pendingInsertionIndex([false, false, true, true]), 2)
  assertEquals(pendingInsertionIndex([true, true]), 0)
  assertEquals(pendingInsertionIndex([false, false]), 2)
  assertEquals(pendingInsertionIndex([]), 0)
})
