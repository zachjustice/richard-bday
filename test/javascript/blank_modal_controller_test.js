import { assertEquals } from "https://deno.land/std/assert/mod.ts"
import { requestModal } from "../../app/javascript/lib/modal_stream.js"

const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/blank_modal_controller.js", import.meta.url))
const controllerSource = source
  .replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  .replace('from "concerns/focus_trap"', `from "${new URL("../../app/javascript/concerns/focus_trap.js", import.meta.url)}"`)
const { default: BlankModalController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

class FakeElement extends EventTarget {
  constructor(name) {
    super()
    this.name = name
    this.isConnected = true
    this.classes = new Set()
    this.attributes = {}
    this.offsetParent = {}
  }
  get classList() {
    const classes = this.classes
    return {
      add: (c) => classes.add(c),
      remove: (c) => classes.delete(c),
      toggle: (c, force) => (force ? classes.add(c) : classes.delete(c)),
      contains: (c) => classes.has(c)
    }
  }
  setAttribute(name, value) { this.attributes[name] = value }
  getAttribute(name) { return this.attributes[name] }
  focus() { globalThis.document.activeElement = this }
  closest() { return null }
}

function withDom(fn) {
  const originals = [globalThis.document, globalThis.setTimeout, globalThis.clearTimeout]
  const timers = []
  const doc = new EventTarget()
  globalThis.document = doc
  globalThis.setTimeout = (cb) => { timers.push(cb); return timers.length }
  globalThis.clearTimeout = (id) => { if (id) timers[id - 1] = null }
  const runTimers = () => timers.splice(0).forEach(cb => cb && cb())
  try {
    fn({ doc, runTimers })
  } finally {
    [globalThis.document, globalThis.setTimeout, globalThis.clearTimeout] = originals
  }
}

function buildModal() {
  const modal = new FakeElement("modal")
  modal.classes.add("hidden")
  modal.attributes["aria-hidden"] = "true"
  const closeButton = new FakeElement("close")
  const tagsInput = new FakeElement("tags")
  modal.querySelector = () => tagsInput
  modal.querySelectorAll = () => [closeButton, tagsInput]

  const controller = new BlankModalController()
  controller.modalTarget = modal
  controller.connect()
  return { controller, modal, closeButton, tagsInput }
}

const escape = (doc) => doc.dispatchEvent(Object.assign(new Event("keydown"), { key: "Escape" }))
const isOpen = (modal) => !modal.classes.has("hidden") && modal.attributes["aria-hidden"] === "false"
const isClosed = (modal) => modal.classes.has("hidden") && modal.attributes["aria-hidden"] === "true"

Deno.test("stream open and close go through the controller", () => {
  withDom(({ doc, runTimers }) => {
    const { modal, tagsInput } = buildModal()
    const editButton = new FakeElement("edit")
    doc.activeElement = editButton

    requestModal(modal, "open")
    runTimers()
    assertEquals(isOpen(modal), true)
    assertEquals(doc.activeElement, tagsInput)

    requestModal(modal, "close")
    assertEquals(isClosed(modal), true)
    assertEquals(doc.activeElement, editButton, "focus returns to the opener")

    // Escape no longer reaches a closed modal.
    requestModal(modal, "open")
    escape(doc)
    assertEquals(isClosed(modal), true)
    escape(doc)
    assertEquals(isClosed(modal), true)
  })
})

Deno.test("Escape closes a stream-opened modal", () => {
  withDom(({ doc }) => {
    const { modal } = buildModal()
    requestModal(modal, "open")
    escape(doc)
    assertEquals(isClosed(modal), true)
  })
})

Deno.test("reopening an open modal keeps the original focus return", () => {
  withDom(({ doc, runTimers }) => {
    const { controller, modal } = buildModal()
    const opener = new FakeElement("add")
    doc.activeElement = opener
    controller.open()
    runTimers()
    requestModal(modal, "open")
    runTimers()
    controller.close()
    assertEquals(doc.activeElement, opener)
  })
})

Deno.test("closing before the focus delay does not pull focus into the hidden modal", () => {
  withDom(({ doc, runTimers }) => {
    const { controller, modal } = buildModal()
    const opener = new FakeElement("add")
    doc.activeElement = opener
    controller.open()
    controller.close()
    runTimers()
    assertEquals(doc.activeElement, opener)
    assertEquals(isClosed(modal), true)
  })
})

Deno.test("focus is not restored to a removed opener", () => {
  withDom(({ doc }) => {
    const { controller } = buildModal()
    const opener = new FakeElement("edit")
    doc.activeElement = opener
    controller.open()
    opener.isConnected = false
    let focused = false
    opener.focus = () => { focused = true }
    controller.close()
    assertEquals(focused, false)
  })
})

Deno.test("without a controller the stream still syncs visibility and aria-hidden", () => {
  const modal = new FakeElement("modal")
  modal.classes.add("hidden")
  requestModal(modal, "open")
  assertEquals(isOpen(modal), true)
  requestModal(modal, "close")
  assertEquals(isClosed(modal), true)
  assertEquals(requestModal(null, "open"), false)
})
