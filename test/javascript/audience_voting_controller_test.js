import { assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so it can run without a
// browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/audience_voting_controller.js", import.meta.url))
const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
const { default: AudienceVotingController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

function classList() {
  const names = new Set()
  return {
    add: (n) => names.add(n),
    remove: (n) => names.delete(n),
    toggle: (n, force) => (force ? names.add(n) : names.delete(n)),
    contains: (n) => names.has(n)
  }
}

function element(attrs = {}) {
  return { dataset: {}, textContent: "", value: "", disabled: false, classList: classList(), setAttribute() {}, ...attrs }
}

function buildController({ answerIds = ["1", "2"] } = {}) {
  const controller = new AudienceVotingController()
  const hasAnswers = answerIds.length > 0
  controller.maxKudosValue = 5
  controller.kudosInputTargets = answerIds.map(id => element({ dataset: { answerId: id } }))
  controller.kudosCountTargets = answerIds.map(id => element({ dataset: { answerId: id } }))
  controller.answerCardTargets = []
  controller.hasFormTarget = hasAnswers
  controller.remainingTarget = element()
  controller.submitBtnTarget = element()
  controller.hasErrorTarget = true
  controller.errorTarget = element()
  controller.errorTarget.classList.add("hidden")
  controller.element = { querySelectorAll: () => [] }
  controller.connect()
  return controller
}

function submitEvent() {
  let prevented = false
  return { preventDefault() { prevented = true }, get prevented() { return prevented } }
}

Deno.test("connect does not fail when the round has no answers", () => {
  const controller = buildController({ answerIds: [] })
  assertEquals(controller.totalKudos(), 0)
})

Deno.test("a failed submission unlocks the form and keeps the chosen kudos", () => {
  const controller = buildController()
  controller.increment({ currentTarget: { dataset: { answerId: "1" } } })
  controller.increment({ currentTarget: { dataset: { answerId: "2" } } })

  const first = submitEvent()
  controller.submit(first)
  assertEquals(first.prevented, false)
  assertEquals(controller.submitBtnTarget.disabled, true)

  // A double click while the request is in flight is ignored.
  const duplicate = submitEvent()
  controller.submit(duplicate)
  assertEquals(duplicate.prevented, true)

  controller.submitEnd({ detail: { success: false } })
  assertEquals(controller.submitted, false)
  assertEquals(controller.submitBtnTarget.disabled, false)
  assertEquals(controller.submitBtnTarget.classList.contains("btn-loading"), false)
  assertEquals(controller.errorTarget.classList.contains("hidden"), false)
  assertEquals(controller.totalKudos(), 2)
  assertEquals(controller.kudosInputTargets.map(i => i.value), [1, 1])

  const retry = submitEvent()
  controller.submit(retry)
  assertEquals(retry.prevented, false)
  assertEquals(controller.errorTarget.classList.contains("hidden"), true)
})

Deno.test("a successful submission stays locked", () => {
  const controller = buildController()
  controller.increment({ currentTarget: { dataset: { answerId: "1" } } })
  controller.submit(submitEvent())

  controller.submitEnd({ detail: { success: true } })
  assertEquals(controller.submitted, true)
  assertEquals(controller.submitBtnTarget.disabled, true)
})
