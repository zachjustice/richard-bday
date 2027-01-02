import { assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so its lifecycle can be
// exercised without a browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/loading_button_controller.js", import.meta.url))
const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
const { default: LoadingButtonController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

class FakeTarget {
  constructor() { this.listeners = [] }
  addEventListener(name, handler, capture = false) { this.listeners.push({ name, handler, capture }) }
  removeEventListener(name, handler, capture = false) {
    this.listeners = this.listeners.filter(l => !(l.name === name && l.handler === handler && l.capture === capture))
  }
  dispatch(name, event = {}) {
    let stopped = false
    const evt = {
      defaultPrevented: false,
      target: this,
      ...event,
      preventDefault() { this.defaultPrevented = true },
      stopImmediatePropagation() { stopped = true }
    }
    for (const listener of [...this.listeners].filter(l => l.name === name)) {
      if (stopped) break
      listener.handler(evt)
    }
    return evt
  }
}

function buildButton(tagName = "BUTTON", disabled = false) {
  const children = []
  const classes = new Set()
  return {
    tagName,
    disabled,
    children,
    classList: { add: c => classes.add(c), remove: c => classes.delete(c), contains: c => classes.has(c) },
    querySelector: () => children[0] || null,
    insertBefore(child) { child.remove = () => children.splice(children.indexOf(child), 1); children.unshift(child) }
  }
}

function buildForm(buttons) {
  const form = new FakeTarget()
  form.closest = () => form
  form.querySelectorAll = () => buttons
  return form
}

// Simulates the browser + Turbo sequence for one submission of `form`.
// Turbo's own submitter handling disables the submitter before
// turbo:submit-start and re-enables it before turbo:submit-end.
function submit(form, submitter, { finish = true } = {}) {
  const submitEvent = form.dispatch("submit", { submitter })
  if (submitEvent.defaultPrevented) return submitEvent
  if (submitter) submitter.disabled = true
  document.dispatch("turbo:submit-start", { target: form, detail: { formSubmission: { submitter } } })
  if (finish) finishSubmission(form, submitter)
  return submitEvent
}

function finishSubmission(form, submitter) {
  if (submitter) submitter.disabled = false
  document.dispatch("turbo:submit-end", { target: form, detail: { success: false } })
}

function withDocument(fn) {
  const original = globalThis.document
  const doc = new FakeTarget()
  doc.createElement = () => ({ className: "", innerHTML: "" })
  globalThis.document = doc
  try {
    fn()
  } finally {
    globalThis.document = original
  }
}

function connect(element, { buttonTargets = [] } = {}) {
  const controller = new LoadingButtonController()
  controller.element = element
  controller.hasButtonTarget = buttonTargets.length > 0
  controller.buttonTargets = buttonTargets
  controller.buttonTarget = buttonTargets[0]
  controller.connect()
  return controller
}

Deno.test("shows loading feedback and blocks duplicate sends while in flight", () => withDocument(() => {
  const button = buildButton()
  const form = buildForm([button])
  button.closest = () => form
  connect(button)

  submit(form, button, { finish: false })
  assertEquals(button.disabled, true)
  assertEquals(button.classList.contains("btn-loading"), true)
  assertEquals(button.children.length, 1)

  // Implicit submission (e.g. pressing Enter) while the request is pending.
  const duplicate = form.dispatch("submit", { submitter: null })
  assertEquals(duplicate.defaultPrevented, true)

  finishSubmission(form, button)
  assertEquals(button.disabled, false)
  assertEquals(button.classList.contains("btn-loading"), false)
  assertEquals(button.children.length, 0)

  // After the submission ends the form can be sent again.
  assertEquals(form.dispatch("submit", { submitter: button }).defaultPrevented, false)
}))

Deno.test("keeps a validation-disabled button disabled after submission ends", () => withDocument(() => {
  const enabled = buildButton("INPUT")
  const validationDisabled = buildButton("INPUT", true)
  const form = buildForm([enabled, validationDisabled])
  enabled.closest = () => form
  validationDisabled.closest = () => form
  connect(enabled)
  connect(validationDisabled)

  submit(form, enabled)

  assertEquals(enabled.disabled, false)
  assertEquals(validationDisabled.disabled, true)
  assertEquals(validationDisabled.classList.contains("btn-loading"), false)
}))

Deno.test("keeps validation state when Turbo re-enables the submitter on failure", () => withDocument(() => {
  // Validation disables the button after the user triggers an implicit submit.
  const button = buildButton("BUTTON", true)
  const form = buildForm([button])
  button.closest = () => form
  connect(button)

  form.dispatch("submit", { submitter: null })
  document.dispatch("turbo:submit-start", { target: form, detail: { formSubmission: {} } })
  assertEquals(button.disabled, true)
  document.dispatch("turbo:submit-end", { target: form, detail: { success: false } })

  assertEquals(button.disabled, true)
}))

Deno.test("form-level controller disables every submit control and restores each one", () => withDocument(() => {
  const primary = buildButton("INPUT")
  const disabledSecondary = buildButton("INPUT", true)
  const form = buildForm([primary, disabledSecondary])
  connect(form)

  submit(form, primary, { finish: false })
  assertEquals(primary.disabled, true)
  assertEquals(disabledSecondary.disabled, true)
  assertEquals(form.dispatch("submit", { submitter: null }).defaultPrevented, true)

  finishSubmission(form, primary)
  assertEquals(primary.disabled, false)
  assertEquals(disabledSecondary.disabled, true)
}))

Deno.test("ignores submissions of other forms", () => withDocument(() => {
  const button = buildButton()
  const form = buildForm([button])
  const otherForm = buildForm([])
  button.closest = () => form
  connect(button)

  document.dispatch("turbo:submit-start", { target: otherForm, detail: { formSubmission: {} } })
  assertEquals(button.disabled, false)
  document.dispatch("turbo:submit-end", { target: otherForm, detail: {} })
  assertEquals(button.disabled, false)
}))

Deno.test("falls back to treating Turbo's submitter as eligible without a submit event", () => withDocument(() => {
  const button = buildButton()
  const form = buildForm([button])
  button.closest = () => form
  connect(button)

  button.disabled = true // Turbo's beforeSubmit
  document.dispatch("turbo:submit-start", { target: form, detail: { formSubmission: { submitter: button } } })
  finishSubmission(form, button)

  assertEquals(button.disabled, false)
}))

Deno.test("disconnect removes all listeners", () => withDocument(() => {
  const button = buildButton()
  const form = buildForm([button])
  button.closest = () => form
  const controller = connect(button)
  controller.disconnect()
  assertEquals(form.listeners.length, 0)
  assertEquals(document.listeners.length, 0)
}))
