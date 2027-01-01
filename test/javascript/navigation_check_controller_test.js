import { assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so its lifecycle can be
// exercised without a browser or the importmap runtime.
const libUrl = new URL("../../app/javascript/lib/navigate_dedupe.js", import.meta.url)
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/navigation_check_controller.js", import.meta.url))
const controllerSource = source
  .replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  .replace('from "lib/navigate_dedupe"', `from "${libUrl}"`)
const {
  default: NavigationCheckController,
  SUBMITTED_GRACE_MS,
  SUBMITTED_POLL_MS
} = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)
const { resetNavigationState, visitPhase } = await import(libUrl.href)

const ROOM = 3

// A fake browser: a nav-updates stream element, deferred fetches, manual timers.
function setup({ path = "/game_prompts/1/results", submittedPhase = null, phaseVersion = 4 } = {}) {
  resetNavigationState()
  const visits = []
  const requests = []
  const timeouts = []
  const intervals = []
  let observerCallback = null
  const stream = {
    attributes: new Set(),
    matches: (selector) => selector === "[data-nav-updates]",
    hasAttribute(name) { return this.attributes.has(name) }
  }
  const originals = {
    document: globalThis.document,
    window: globalThis.window,
    fetch: globalThis.fetch,
    Turbo: globalThis.Turbo,
    MutationObserver: globalThis.MutationObserver,
    setTimeout: globalThis.setTimeout,
    clearTimeout: globalThis.clearTimeout,
    setInterval: globalThis.setInterval,
    clearInterval: globalThis.clearInterval
  }

  globalThis.window = { location: { pathname: path } }
  globalThis.document = {
    visibilityState: "visible",
    documentElement: {},
    addEventListener() {},
    removeEventListener() {},
    querySelector: () => (stream.attributes.has("connected") ? stream : null)
  }
  globalThis.Turbo = {
    visit(url) {
      visits.push(url)
      globalThis.window.location.pathname = url
    }
  }
  globalThis.MutationObserver = class {
    constructor(callback) { observerCallback = callback }
    observe() {}
    disconnect() { observerCallback = null }
  }
  globalThis.fetch = (url, { signal }) => new Promise((resolve, reject) => {
    const request = {
      url: new URL(url, "http://test"),
      reply(body) { resolve({ json: async () => body }) }
    }
    signal.addEventListener("abort", () => reject(Object.assign(new Error("aborted"), { name: "AbortError" })))
    requests.push(request)
  })
  globalThis.setTimeout = (fn, ms) => { timeouts.push({ fn, ms }); return timeouts.length }
  globalThis.clearTimeout = () => {}
  globalThis.setInterval = (fn, ms) => { intervals.push({ fn, ms }); return intervals.length }
  globalThis.clearInterval = () => {}

  const controller = new NavigationCheckController()
  controller.element = { isConnected: true }
  controller.roomIdValue = ROOM
  controller.hasPhaseVersionValue = phaseVersion != null
  controller.phaseVersionValue = phaseVersion
  controller.hasSubmittedPhaseValue = submittedPhase != null
  controller.submittedPhaseValue = submittedPhase

  return {
    controller,
    visits,
    requests,
    timeouts,
    intervals,
    connectStream() {
      stream.attributes.add("connected")
      observerCallback?.([{ attributeName: "connected", target: stream }])
    },
    dropStream() {
      stream.attributes.delete("connected")
      observerCallback?.([{ attributeName: "connected", target: stream }])
    },
    restore() {
      controller.disconnect()
      Object.assign(globalThis, originals)
    }
  }
}

const settle = () => new Promise((resolve) => queueMicrotask(() => Promise.resolve().then(resolve)))
const flush = async () => { for (let i = 0; i < 5; i++) await settle() }

Deno.test("every stream reconnect checks where the player belongs", async () => {
  const env = setup({ path: "/game_prompts/1/voting" })
  try {
    env.controller.connect()
    assertEquals(env.requests.length, 0)

    env.connectStream()
    assertEquals(env.requests.length, 1)
    env.requests[0].reply({ redirect_to: null, phase_version: 4 })
    await flush()

    // The socket drops; the results broadcast is sent while it is down.
    env.dropStream()
    assertEquals(env.requests.length, 1)
    env.connectStream()
    assertEquals(env.requests.length, 2)
    assertEquals(env.requests[1].url.searchParams.get("current_path"), "/game_prompts/1/voting")
    env.requests[1].reply({ redirect_to: "/game_prompts/1/results", phase_version: 5 })
    await flush()
    assertEquals(env.visits, ["/game_prompts/1/results"])
  } finally {
    env.restore()
  }
})

Deno.test("a stream that connected before the controller still triggers a check", () => {
  const env = setup({ path: "/rooms/3/story" })
  try {
    env.connectStream()
    env.controller.connect()
    assertEquals(env.requests.length, 1)
  } finally {
    env.restore()
  }
})

Deno.test("a reply older than a broadcast already followed is ignored", async () => {
  const env = setup({ path: "/game_prompts/1/results", submittedPhase: "Voting" })
  try {
    env.controller.connect()
    env.connectStream()

    // While the check is in flight the next round's broadcast arrives but its
    // visit has not changed the URL yet.
    globalThis.Turbo.visit = (url) => env.visits.push(url)
    visitPhase("/game_prompts/2", { source: "broadcast", roomId: ROOM, version: 6 })
    env.requests[0].reply({ redirect_to: "/game_prompts/1/results", phase_version: 5 })
    await flush()
    assertEquals(env.visits, ["/game_prompts/2"])
  } finally {
    env.restore()
  }
})

Deno.test("a reply is ignored once the page has moved on", async () => {
  const env = setup({ path: "/game_prompts/1/waiting", submittedPhase: "Answering" })
  try {
    env.controller.connect()
    env.connectStream()
    globalThis.window.location.pathname = "/game_prompts/1/voting"
    env.requests[0].reply({ redirect_to: "/game_prompts/1/waiting", phase_version: 5 })
    await flush()
    assertEquals(env.visits, [])
  } finally {
    env.restore()
  }
})

Deno.test("a reconnect during an in-flight check discards that reply and asks again", async () => {
  const env = setup({ path: "/game_prompts/1/voting" })
  try {
    env.controller.connect()
    env.connectStream()
    env.dropStream()
    env.connectStream()
    assertEquals(env.requests.length, 1)

    env.requests[0].reply({ redirect_to: "/game_prompts/1/voting-old", phase_version: 4 })
    await flush()
    assertEquals(env.visits, [])
    assertEquals(env.requests.length, 2)

    env.requests[1].reply({ redirect_to: "/game_prompts/1/results", phase_version: 5 })
    await flush()
    assertEquals(env.visits, ["/game_prompts/1/results"])
  } finally {
    env.restore()
  }
})

Deno.test("Counting Votes refreshes in place when the room reaches Results", async () => {
  const env = setup({ path: "/game_prompts/1/results", submittedPhase: "Voting", phaseVersion: 4 })
  try {
    env.controller.connect()
    env.connectStream()
    assertEquals(env.requests[0].url.searchParams.get("submitted_phase"), "Voting")
    env.requests[0].reply({ redirect_to: "/game_prompts/1/results", phase_version: 5 })
    await flush()
    assertEquals(env.visits, ["/game_prompts/1/results"])

    // The matching broadcast arrives afterwards and is not visited twice.
    assertEquals(visitPhase("/game_prompts/1/results", { source: "broadcast", roomId: ROOM, version: 5 }), false)
  } finally {
    env.restore()
  }
})

Deno.test("submitted screens re-check after the grace period and then poll", async () => {
  const env = setup({ path: "/game_prompts/1/waiting", submittedPhase: "Answering" })
  try {
    env.controller.connect()
    assertEquals(env.timeouts.map(({ ms }) => ms), [SUBMITTED_GRACE_MS])
    assertEquals(env.intervals.map(({ ms }) => ms), [SUBMITTED_POLL_MS])
    assertEquals(SUBMITTED_GRACE_MS > 1000, true, "grace must outlast the duplicate-visit window")

    env.timeouts[0].fn()
    assertEquals(env.requests.length, 1)
    env.requests[0].reply({ redirect_to: null, phase_version: 4 })
    await flush()

    env.intervals[0].fn()
    assertEquals(env.requests.length, 2)
    env.requests[1].reply({ redirect_to: "/game_prompts/1/voting", phase_version: 5 })
    await flush()
    assertEquals(env.visits, ["/game_prompts/1/voting"])
  } finally {
    env.restore()
  }
})

Deno.test("active phase screens do not poll", () => {
  const env = setup({ path: "/game_prompts/1" })
  try {
    env.controller.connect()
    assertEquals([env.timeouts.length, env.intervals.length], [0, 0])
  } finally {
    env.restore()
  }
})

Deno.test("hidden tabs wait until visible before checking", () => {
  const env = setup({ path: "/game_prompts/1" })
  try {
    globalThis.document.visibilityState = "hidden"
    env.controller.connect()
    env.connectStream()
    assertEquals(env.requests.length, 0)
    globalThis.document.visibilityState = "visible"
    env.controller.handleVisibilityChange()
    assertEquals(env.requests.length, 1)
  } finally {
    env.restore()
  }
})
