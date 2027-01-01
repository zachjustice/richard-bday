import { assertEquals } from "https://deno.land/std/assert/mod.ts"
import {
  shouldDedupeNavigate,
  navigationDecision,
  initialNavigationState,
  notePhaseVersionState
} from "../../app/javascript/lib/navigate_dedupe.js"

Deno.test("dedupes when same url arrives within the threshold window", () => {
  assertEquals(shouldDedupeNavigate("/game_prompts/1/voting", "/game_prompts/1/voting", 1000, 1500, 1000), true)
})

Deno.test("does not dedupe when url differs", () => {
  assertEquals(shouldDedupeNavigate("/game_prompts/2/voting", "/game_prompts/1/voting", 1000, 1500, 1000), false)
})

Deno.test("does not dedupe when same url arrives outside the threshold window", () => {
  assertEquals(shouldDedupeNavigate("/game_prompts/1/voting", "/game_prompts/1/voting", 1000, 5000, 1000), false)
})

Deno.test("does not dedupe at the exact threshold boundary", () => {
  assertEquals(shouldDedupeNavigate("/game_prompts/1/voting", "/game_prompts/1/voting", 1000, 2000, 1000), false)
})

Deno.test("does not dedupe on the very first navigate (no previous url)", () => {
  assertEquals(shouldDedupeNavigate("/game_prompts/1/voting", null, 0, 500, 1000), false)
})

const ROOM = 7
const knownAt = (version) => notePhaseVersionState(initialNavigationState(), ROOM, version)
const decide = (request, state, now = 10_000) => navigationDecision({ roomId: ROOM, ...request }, state, now)

Deno.test("a broadcast for a newer phase is visited and raises the known version", () => {
  const { visit, state } = decide({ url: "/game_prompts/1/voting", source: "broadcast", version: 4 }, knownAt(3))
  assertEquals(visit, true)
  assertEquals(state.version, 4)
})

Deno.test("a late broadcast for the current or an older phase is ignored", () => {
  assertEquals(decide({ url: "/game_prompts/1/voting", source: "broadcast", version: 4 }, knownAt(4)).visit, false)
  assertEquals(decide({ url: "/game_prompts/1/voting", source: "broadcast", version: 3 }, knownAt(5)).visit, false)
})

Deno.test("broadcasts delivered out of order keep the newest destination", () => {
  let state = knownAt(3)
  const newer = decide({ url: "/game_prompts/2", source: "broadcast", version: 6 }, state)
  state = newer.state
  const older = decide({ url: "/game_prompts/1/results", source: "broadcast", version: 5 }, state, 12_000)
  assertEquals([newer.visit, older.visit], [true, false])
})

Deno.test("the same results URL is revisited when it names a newer phase", () => {
  // Counting Votes -> Round Complete keeps /results; a check visited it first.
  let state = knownAt(4)
  const first = decide({ url: "/game_prompts/1/results", source: "check", version: 4 }, state, 10_000)
  state = first.state
  const refresh = decide({ url: "/game_prompts/1/results", source: "broadcast", version: 5 }, state, 10_200)
  assertEquals([first.visit, refresh.visit], [true, true])
})

Deno.test("the same URL and version within the window is a duplicate", () => {
  let state = knownAt(4)
  state = decide({ url: "/game_prompts/1/results", source: "broadcast", version: 5 }, state, 10_000).state
  assertEquals(decide({ url: "/game_prompts/1/results", source: "check", version: 5 }, state, 10_400).visit, false)
  assertEquals(decide({ url: "/game_prompts/1/results", source: "check", version: 5 }, state, 11_500).visit, true)
})

Deno.test("a check reply may redirect within the known phase but not to an older one", () => {
  assertEquals(decide({ url: "/game_prompts/1/results", source: "check", version: 4 }, knownAt(4)).visit, true)
  assertEquals(decide({ url: "/game_prompts/1/voting", source: "check", version: 3 }, knownAt(4)).visit, false)
})

Deno.test("a different room starts a fresh version sequence", () => {
  const state = knownAt(40)
  const { visit } = navigationDecision({ url: "/game_prompts/9", source: "broadcast", roomId: 8, version: 1 }, state, 10_000)
  assertEquals(visit, true)
})

Deno.test("unversioned direct replies are followed apart from duplicates", () => {
  let state = knownAt(40)
  const first = navigationDecision({ url: "/rooms/7/story" }, state, 10_000)
  state = first.state
  assertEquals(first.visit, true)
  assertEquals(navigationDecision({ url: "/rooms/7/story" }, state, 10_100).visit, false)
  // The matching broadcast lands right after the direct reply.
  assertEquals(decide({ url: "/rooms/7/story", source: "broadcast", version: 41 }, state, 10_200).visit, false)
})

Deno.test("a rendered page version never lowers the known version", () => {
  assertEquals(notePhaseVersionState(knownAt(6), ROOM, 4).version, 6)
  assertEquals(notePhaseVersionState(knownAt(6), ROOM, 9).version, 9)
  assertEquals(notePhaseVersionState(knownAt(6), 8, 2), { ...knownAt(6), roomId: 8, version: 2 })
})
