import { assert, assertEquals } from "https://deno.land/std/assert/mod.ts"
import { installAdmissionRenewal } from "../../app/javascript/discord/cable_admission.js"

// Minimal stand-in for ActionCable's Connection: open() creates a socket using
// whatever ticket the consumer URL would carry at that moment.
function fakeConnection(currentTicket) {
  const connection = {
    active: false,
    sockets: [],
    monitor: {
      running: false,
      start() { this.running = true },
      stop() { this.running = false }
    },
    isActive() { return this.active },
    open() {
      if (this.active) return false
      this.sockets.push(currentTicket())
      this.active = true
      this.monitor.start()
      return true
    },
    // Mirrors ActionCable: reopen() calls this.open, which must be the wrapper.
    reopen() {
      return this.open()
    },
    drop() { this.active = false }
  }
  return connection
}

function deferred() {
  let resolve
  const promise = new Promise((r) => { resolve = r })
  return { promise, resolve }
}

function setup(responses) {
  let ticket = null
  let expiredCalls = 0
  let fetches = 0
  const connection = fakeConnection(() => ticket)
  const renewal = installAdmissionRenewal(connection, {
    fetchTicket: () => {
      const next = responses[fetches++]
      return typeof next === "function" ? next() : Promise.resolve(next)
    },
    onTicket: (t) => { ticket = t },
    onExpired: () => { expiredCalls++ }
  })
  return { connection, renewal, get fetches() { return fetches }, get expiredCalls() { return expiredCalls } }
}

Deno.test("each reconnect fetches a fresh ticket instead of reusing the first", async () => {
  const ctx = setup([{ status: "ok", ticket: "t1" }, { status: "ok", ticket: "t2" }])

  assertEquals(ctx.renewal.state, "idle")
  ctx.connection.open()
  assertEquals(ctx.renewal.state, "fetching")
  await ctx.renewal.pending
  assertEquals(ctx.renewal.state, "idle")
  assertEquals(ctx.connection.sockets, ["t1"])

  // Socket dropped (ticket long since expired server-side); monitor reopens.
  ctx.connection.drop()
  ctx.connection.reopen()
  await ctx.renewal.pending

  assertEquals(ctx.connection.sockets, ["t1", "t2"])
  assertEquals(ctx.fetches, 2)
})

Deno.test("concurrent open calls share one ticket request and one socket", async () => {
  const gate = deferred()
  const ctx = setup([() => gate.promise])

  assert(ctx.connection.open())
  assert(ctx.connection.open())
  ctx.connection.reopen()
  assertEquals(ctx.fetches, 1)

  gate.resolve({ status: "ok", ticket: "shared" })
  await ctx.renewal.pending

  assertEquals(ctx.connection.sockets, ["shared"])
})

Deno.test("expired activity stops reconnecting and offers recovery once", async () => {
  const ctx = setup([{ status: "ok", ticket: "t1" }, { status: "expired" }])

  ctx.connection.open()
  await ctx.renewal.pending
  ctx.connection.drop()
  ctx.connection.reopen()
  await ctx.renewal.pending

  assertEquals(ctx.expiredCalls, 1)
  assert(ctx.renewal.expired)
  assertEquals(ctx.renewal.state, "expired")
  assertEquals(ctx.renewal.pending, null)
  assertEquals(ctx.connection.monitor.running, false)

  // Further reconnect attempts are inert: no fetch, no socket, no new prompt.
  assertEquals(ctx.connection.open(), false)
  assertEquals(ctx.fetches, 2)
  assertEquals(ctx.connection.sockets, ["t1"])
  assertEquals(ctx.expiredCalls, 1)
})

Deno.test("transient ticket failures keep the monitor polling for a retry", async () => {
  const ctx = setup([{ status: "error" }, () => Promise.reject(new Error("offline")), { status: "ok", ticket: "t3" }])

  ctx.connection.open()
  await ctx.renewal.pending
  assertEquals(ctx.connection.sockets, [])
  assertEquals(ctx.renewal.state, "idle")
  assertEquals(ctx.renewal.pending, null)
  assert(ctx.connection.monitor.running)

  ctx.connection.reopen()
  await ctx.renewal.pending
  assertEquals(ctx.connection.sockets, [])
  assert(ctx.connection.monitor.running)

  ctx.connection.reopen()
  await ctx.renewal.pending
  assertEquals(ctx.connection.sockets, ["t3"])
  assertEquals(ctx.expiredCalls, 0)
})

Deno.test("open on an already active socket defers to ActionCable without fetching", () => {
  const ctx = setup([])
  ctx.connection.active = true

  assertEquals(ctx.connection.open(), false)
  assertEquals(ctx.fetches, 0)
})
