import { assert, assertEquals, assertFalse } from "https://deno.land/std/assert/mod.ts"
import { AdvanceCountdown } from "../../app/javascript/lib/advance_countdown.js"

Deno.test("asks to advance exactly once when the countdown runs out", () => {
  const c = new AdvanceCountdown(15, 0)
  assertFalse(c.tick(14_000))
  assert(c.tick(15_000))
  assert(c.advance())
  assertFalse(c.tick(16_000))
  assertFalse(c.tick(60_000))
  assertFalse(c.running)
})

Deno.test("a paused countdown never advances, however long it waits", () => {
  const c = new AdvanceCountdown(15, 0)
  c.tick(5_000)
  assert(c.pause())
  assertFalse(c.tick(1_000_000))
  assertEquals(c.remaining, 10)
})

Deno.test("resuming keeps the time left at the pause", () => {
  const c = new AdvanceCountdown(15, 0)
  c.tick(5_000)
  c.pause()
  assert(c.resume(100_000))
  assertFalse(c.tick(109_000))
  assert(c.tick(110_000))
  assert(c.advance())
  assertFalse(c.tick(111_000))
})

Deno.test("a manual advance stops the countdown from advancing again", () => {
  const c = new AdvanceCountdown(15, 0)
  c.tick(3_000)
  assert(c.advance())
  assertFalse(c.advance())
  assertFalse(c.tick(20_000))
  assertFalse(c.resume(20_000))
})

Deno.test("pause and resume are ignored after the advance", () => {
  const c = new AdvanceCountdown(15, 0)
  assert(c.tick(15_000))
  assert(c.advance())
  assertFalse(c.pause())
  assertFalse(c.resume(16_000))
  assertFalse(c.advance())
})
