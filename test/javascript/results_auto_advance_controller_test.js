import { assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so its lifecycle can be
// exercised without a browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/results_auto_advance_controller.js", import.meta.url))
const controllerSource = source
  .replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  .replace('from "lib/timer_phase"', `from "${new URL("../../app/javascript/lib/timer_phase.js", import.meta.url)}"`)
  .replace('from "lib/advance_countdown"', `from "${new URL("../../app/javascript/lib/advance_countdown.js", import.meta.url)}"`)
const { default: ResultsAutoAdvanceController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

Deno.test("a controller reconnect accepts manual and timed submits after an earlier submit", () => {
  const listeners = new Map()
  const submissions = []
  const form = {
    addEventListener(name, handler) { listeners.set(name, handler) },
    removeEventListener(name, handler) { if (listeners.get(name) === handler) listeners.delete(name) },
    requestSubmit() {
      const event = { defaultPrevented: false, preventDefault() { this.defaultPrevented = true } }
      listeners.get("submit")(event)
      submissions.push(!event.defaultPrevented)
    }
  }
  const element = { contains() { return true } }
  const target = () => ({ style: {}, classList: { add() {}, remove() {} }, setAttribute() {}, removeAttribute() {} })
  const originalDocument = globalThis.document
  const originalFrame = globalThis.requestAnimationFrame
  const originalCancel = globalThis.cancelAnimationFrame
  globalThis.document = { body: element, activeElement: element, addEventListener() {}, removeEventListener() {} }
  globalThis.requestAnimationFrame = () => 1
  globalThis.cancelAnimationFrame = () => {}

  try {
    const controller = new ResultsAutoAdvanceController()
    controller.durationValue = 15
    controller.seededValue = true
    controller.element = element
    controller.formTarget = form
    controller.circleTarget = target()
    controller.displayTarget = target()
    controller.timerButtonTarget = target()
    controller.pauseIconTarget = target()
    controller.playIconTarget = target()

    controller.connect()
    form.requestSubmit()
    form.requestSubmit()
    assertEquals(submissions, [true, false])
    controller.disconnect()

    controller.connect()
    form.requestSubmit()
    assertEquals(submissions, [true, false, true])
    controller.disconnect()

    controller.connect()
    controller.countdown.startedAt -= 16_000
    controller.animate()
    assertEquals(submissions, [true, false, true, true])
    controller.disconnect()
  } finally {
    globalThis.document = originalDocument
    globalThis.requestAnimationFrame = originalFrame
    globalThis.cancelAnimationFrame = originalCancel
  }
})
