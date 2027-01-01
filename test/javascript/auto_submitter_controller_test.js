import { assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so its lifecycle can be
// exercised without a browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/auto_submitter_controller.js", import.meta.url))
const controllerSource = source
  .replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  .replace('from "lib/timer_phase"', `from "${new URL("../../app/javascript/lib/timer_phase.js", import.meta.url)}"`)
const { default: AutoSubmitterController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

function withBrowserStubs(fn) {
  const originals = [globalThis.document, globalThis.requestAnimationFrame, globalThis.cancelAnimationFrame]
  const frames = []
  globalThis.document = {
    createElement: () => ({ setAttribute() {}, remove() {} })
  }
  globalThis.requestAnimationFrame = (callback) => { frames.push(callback); return frames.length }
  globalThis.cancelAnimationFrame = () => {}
  try {
    fn()
  } finally {
    [globalThis.document, globalThis.requestAnimationFrame, globalThis.cancelAnimationFrame] = originals
  }
}

function buildController(text, durationSeconds = 5) {
  const listeners = new Map()
  const submissions = []
  const form = {
    addEventListener(name, handler) { listeners.set(name, handler) },
    removeEventListener(name, handler) { if (listeners.get(name) === handler) listeners.delete(name) },
    requestSubmit() {
      submissions.push("submit")
      listeners.get("submit")?.({})
    }
  }
  const controller = new AutoSubmitterController()
  controller.durationValue = durationSeconds
  controller.displayAtValue = new Date().toISOString()
  controller.element = { setAttribute() {}, appendChild() {} }
  controller.hasFormTarget = true
  controller.formTarget = form
  controller.hasTextTarget = true
  controller.textTarget = { value: text }
  controller.hasContainerTarget = false
  controller.hasDisplayTarget = false

  const expire = () => {
    controller.startTime -= (durationSeconds + 1) * 1000
    controller.animate()
  }
  const manualSubmit = () => listeners.get("submit")?.({})
  return { controller, submissions, expire, manualSubmit, listeners }
}

Deno.test("submits nonblank text once when the countdown reaches zero", () => {
  withBrowserStubs(() => {
    const { controller, submissions, expire } = buildController("my answer")
    controller.connect()
    assertEquals(submissions, [])
    expire()
    expire()
    assertEquals(submissions, ["submit"])
    controller.disconnect()
    assertEquals(submissions, ["submit"])
  })
})

Deno.test("an already expired countdown submits once on connect", () => {
  withBrowserStubs(() => {
    const { controller, submissions, expire } = buildController("late answer", -1)
    controller.connect()
    expire()
    assertEquals(submissions, ["submit"])
  })
})

Deno.test("blank or whitespace-only text is never submitted", () => {
  withBrowserStubs(() => {
    for (const text of ["", "   \n\t"]) {
      const { controller, submissions, expire } = buildController(text)
      controller.connect()
      expire()
      assertEquals(submissions, [])
      controller.disconnect()
    }
  })
})

Deno.test("a manual submit prevents the timed submit", () => {
  withBrowserStubs(() => {
    const { controller, submissions, expire, manualSubmit } = buildController("my answer")
    controller.connect()
    manualSubmit()
    expire()
    assertEquals(submissions, [])
  })
})

Deno.test("leaving the page stops the countdown without submitting", () => {
  withBrowserStubs(() => {
    const { controller, submissions, listeners } = buildController("my answer")
    controller.connect()
    controller.disconnect()
    assertEquals(submissions, [])
    assertEquals(listeners.has("submit"), false)
  })
})
