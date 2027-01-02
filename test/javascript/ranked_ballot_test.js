import { assertEquals } from "https://deno.land/std/assert/mod.ts"
import {
  ballotFromValues,
  ballotStatus,
  emptyBallot,
  placeAnswer,
  removeAnswer,
  submittedRankings,
  unrankedAnswers
} from "../../app/javascript/lib/ranked_ballot.js"

const order = ["a", "b", "c", "d"]

function assertSingleOrdering(ballot) {
  const ranked = ballot.filter(Boolean)
  assertEquals(new Set(ranked).size, ranked.length, `duplicate answer in ${JSON.stringify(ballot)}`)
  assertEquals(ranked.length + unrankedAnswers(ballot, order).length, order.length)
}

Deno.test("placing from the pool fills an empty slot", () => {
  assertEquals(placeAnswer(emptyBallot(3), "a", 1), [null, "a", null])
})

Deno.test("placing from the pool into a filled slot returns the occupant to the pool", () => {
  const ballot = placeAnswer(placeAnswer(emptyBallot(3), "a", 0), "b", 0)
  assertEquals(ballot, ["b", null, null])
  assertEquals(unrankedAnswers(ballot, order), ["a", "c", "d"])
})

Deno.test("moving between slots swaps the two answers", () => {
  let ballot = placeAnswer(emptyBallot(3), "a", 0)
  ballot = placeAnswer(ballot, "b", 2)
  assertEquals(placeAnswer(ballot, "b", 0), ["b", null, "a"])
})

Deno.test("moving a ranked answer into an empty slot vacates its old slot", () => {
  const ballot = placeAnswer(placeAnswer(emptyBallot(3), "a", 0), "a", 2)
  assertEquals(ballot, [null, null, "a"])
})

Deno.test("placing an answer on its own slot is a no-op", () => {
  const ballot = placeAnswer(emptyBallot(3), "a", 1)
  assertEquals(placeAnswer(ballot, "a", 1), ballot)
})

Deno.test("out-of-range slots leave the ballot unchanged", () => {
  const ballot = placeAnswer(emptyBallot(2), "a", 0)
  assertEquals(placeAnswer(ballot, "b", 5), ballot)
  assertEquals(placeAnswer(ballot, "b", -1), ballot)
})

Deno.test("removing returns the answer to the pool in original order", () => {
  let ballot = placeAnswer(emptyBallot(3), "b", 0)
  ballot = placeAnswer(ballot, "c", 1)
  ballot = removeAnswer(ballot, "b")
  assertEquals(ballot, [null, "c", null])
  assertEquals(unrankedAnswers(ballot, order), ["a", "b", "d"])
})

Deno.test("any sequence of mixed-mode moves keeps a single ordering", () => {
  // Deterministic pseudo-random walk over place/swap/remove operations.
  let seed = 7
  const rand = (n) => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed % n }
  let ballot = emptyBallot(3)
  for (let i = 0; i < 500; i++) {
    const id = order[rand(order.length)]
    ballot = rand(4) === 0 ? removeAnswer(ballot, id) : placeAnswer(ballot, id, rand(3))
    assertSingleOrdering(ballot)
  }
})

Deno.test("reconnect rebuilds the same ballot from hidden input values", () => {
  let ballot = placeAnswer(emptyBallot(3), "c", 0)
  ballot = placeAnswer(ballot, "a", 2)
  const values = ballot.map(id => id || "")
  assertEquals(ballotFromValues(values, 3, order), ballot)
})

Deno.test("rebuilding drops duplicates and unknown ids", () => {
  assertEquals(ballotFromValues(["a", "a", "zz"], 3, order), ["a", null, null])
  assertEquals(ballotFromValues(["1", "", "2", "3"], 3, ["1", "2", "3"]), ["1", null, "2"])
})

Deno.test("status distinguishes no-choice, empty, partial and complete ballots", () => {
  assertEquals(ballotStatus(emptyBallot(0), 0), "no-choices")
  assertEquals(ballotStatus(emptyBallot(3), 4), "empty")
  assertEquals(ballotStatus(["a", null, null], 4), "partial")
  assertEquals(ballotStatus(["a", "b", "c"], 4), "complete")
  assertEquals(ballotStatus(["a", "b"], 2), "complete")
})

Deno.test("submitted rankings mirror the filled slots", () => {
  assertEquals(submittedRankings(["b", null, "a"]), { "1": "b", "3": "a" })
  assertEquals(submittedRankings(emptyBallot(3)), {})
})
