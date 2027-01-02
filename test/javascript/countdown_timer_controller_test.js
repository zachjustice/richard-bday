import { assert, assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so its lifecycle can be
// exercised without a browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/countdown_timer_controller.js", import.meta.url))
const controllerSource = source
  .replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  .replace('from "lib/timer_phase"', `from "${new URL("../../app/javascript/lib/timer_phase.js", import.meta.url)}"`)
const { default: CountdownTimerController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

const CIRCUMFERENCE = 2 * Math.PI * 45

// Fake clock, animation frames and timers so a test controls time directly.
function withBrowserStubs(fn) {
  const keys = ["document", "requestAnimationFrame", "cancelAnimationFrame", "setTimeout", "clearTimeout"]
  const originals = keys.map((key) => globalThis[key])
  const originalNow = Date.now
  const clock = { now: 1_000_000 }
  const frames = new Map()
  const timers = new Map()
  let nextId = 1
  const announcements = []
  globalThis.document = {
    visibilityState: "visible",
    addEventListener() {},
    removeEventListener() {},
    createElement: () => {
      const node = { setAttribute() {}, remove() {} }
      let text = ""
      Object.defineProperty(node, "textContent", {
        get: () => text,
        set: (value) => { text = value; if (value) announcements.push(value) }
      })
      return node
    }
  }
  globalThis.requestAnimationFrame = (callback) => { frames.set(nextId, callback); return nextId++ }
  globalThis.cancelAnimationFrame = (id) => frames.delete(id)
  globalThis.setTimeout = (callback) => { timers.set(nextId, callback); return nextId++ }
  globalThis.clearTimeout = (id) => timers.delete(id)
  Date.now = () => clock.now

  const flush = () => {
    const pendingFrames = [...frames.values()]
    frames.clear()
    pendingFrames.forEach((callback) => callback())
    const pendingTimers = [...timers.values()]
    timers.clear()
    pendingTimers.forEach((callback) => callback())
  }
  const advance = (seconds) => { clock.now += seconds * 1000; flush() }

  try {
    fn({ clock, advance, flush, announcements })
  } finally {
    keys.forEach((key, index) => { globalThis[key] = originals[index] })
    Date.now = originalNow
  }
}

function buildElement() {
  const attributes = { "data-phase": "green" }
  const style = { values: {}, setProperty(name, value) { this.values[name] = value } }
  return {
    dataset: {},
    style,
    getAttribute: (name) => attributes[name] ?? null,
    setAttribute: (name, value) => { attributes[name] = value },
    appendChild() {}
  }
}

function buildController(element, { duration = 60, autoStart = true, urgencyThreshold = 0 } = {}) {
  const controller = new CountdownTimerController()
  controller.element = element
  controller.durationValue = duration
  controller.autoStartValue = autoStart
  controller.urgencyThresholdValue = urgencyThreshold
  controller.urgencyScaleValue = 3
  controller.displayTarget = { textContent: "" }
  controller.circleTarget = { style: {} }
  return controller
}

function assertEmptyRing(controller) {
  const offset = controller.circleTarget.style.strokeDashoffset
  assert(Number.isFinite(offset), `expected a finite dash offset, got ${offset}`)
  assertEquals(offset, CIRCUMFERENCE)
  assertEquals(controller.displayTarget.textContent, "0:00")
  assertEquals(controller.element.getAttribute("data-phase"), "zero")
}

Deno.test("a zero-duration timer renders an empty ring", () => {
  withBrowserStubs(({ flush }) => {
    const controller = buildController(buildElement(), { duration: 0 })
    controller.connect()
    flush()
    assertEmptyRing(controller)
  })
})

Deno.test("an already expired (negative) timer renders an empty ring", () => {
  withBrowserStubs(({ flush }) => {
    const controller = buildController(buildElement(), { duration: -4.2, urgencyThreshold: 30 })
    controller.connect()
    flush()
    assertEmptyRing(controller)
    assertEquals(controller.element.dataset.urgency, undefined)
  })
})

Deno.test("a timer that is not auto-started but has no time renders an empty ring", () => {
  withBrowserStubs(() => {
    const controller = buildController(buildElement(), { duration: 0, autoStart: false })
    controller.connect()
    assertEmptyRing(controller)
  })
})

Deno.test("reaching zero leaves a valid empty ring", () => {
  withBrowserStubs(({ advance }) => {
    const controller = buildController(buildElement(), { duration: 10 })
    controller.connect()
    assertEquals(controller.circleTarget.style.strokeDashoffset, 0)
    advance(11)
    assertEmptyRing(controller)
  })
})

Deno.test("reconnecting resumes from the original deadline", () => {
  withBrowserStubs(({ advance }) => {
    const element = buildElement()
    const first = buildController(element, { duration: 60 })
    first.connect()
    advance(20)
    first.disconnect()
    advance(10)

    const second = buildController(element, { duration: 60 })
    second.connect()
    assertEquals(second.displayTarget.textContent, "0:30")
  })
})

Deno.test("a sleeping tab catches up to the deadline on its next frame", () => {
  withBrowserStubs(({ advance }) => {
    const controller = buildController(buildElement(), { duration: 60 })
    controller.connect()
    advance(45)
    assertEquals(controller.displayTarget.textContent, "0:15")
  })
})

Deno.test("urgency is announced once per countdown, including across reconnects", () => {
  withBrowserStubs(({ advance, announcements }) => {
    const element = buildElement()
    const first = buildController(element, { duration: 120, urgencyThreshold: 30 })
    first.connect()
    advance(95) // 25s left: urgency and red phase cross in the same frame
    advance(1)
    first.disconnect()

    const second = buildController(element, { duration: 120, urgencyThreshold: 30 })
    second.connect()
    advance(1)
    advance(1)

    const urgent = announcements.filter((message) => message.endsWith("seconds remaining!"))
    assertEquals(urgent, ["25 seconds remaining!"])
    assertEquals(announcements.filter((message) => message.startsWith("Urgent:")), [])
    assertEquals(element.dataset.urgency, "active")
    assertEquals(second.element.style.values["--urgency-scale"], 3)
  })
})

Deno.test("urgency names the time actually left when joining late", () => {
  withBrowserStubs(({ flush, announcements }) => {
    const controller = buildController(buildElement(), { duration: 9.4, urgencyThreshold: 30 })
    controller.connect()
    flush()
    assertEquals(announcements.filter((message) => message.endsWith("seconds remaining!")), ["10 seconds remaining!"])
  })
})
