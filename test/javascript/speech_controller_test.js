import { assert, assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so narration can be
// exercised without a browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/speech_controller.js", import.meta.url))
const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
const { default: SpeechController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

function fakeButton() {
  return {
    textContent: "",
    disabled: false,
    attributes: {},
    setAttribute(name, value) { this.attributes[name] = value }
  }
}

function withWindow(win, fn) {
  const original = globalThis.window
  globalThis.window = win
  try {
    return fn()
  } finally {
    globalThis.window = original
  }
}

function supportedWindow() {
  const listeners = new Map()
  const synth = {
    queue: [],
    cancels: 0,
    speak(utterance) { this.queue.push(utterance) },
    cancel() {
      this.cancels++
      const dropped = this.queue
      this.queue = []
      dropped.forEach((utterance) => utterance.onerror?.({ error: "canceled" }))
    }
  }
  class SpeechSynthesisUtterance {
    constructor(text) { this.text = text }
  }
  return {
    speechSynthesis: synth,
    SpeechSynthesisUtterance,
    listeners,
    addEventListener(name, handler) { listeners.set(name, handler) },
    removeEventListener(name, handler) { if (listeners.get(name) === handler) listeners.delete(name) }
  }
}

function buildController(text = "Once upon a time.") {
  const controller = new SpeechController()
  controller.textValue = text
  controller.hasButtonTarget = true
  controller.buttonTarget = fakeButton()
  return controller
}

Deno.test("repeated activation toggles narration instead of queueing overlapping speech", () => {
  const win = supportedWindow()
  withWindow(win, () => {
    const controller = buildController()
    controller.connect()
    assertEquals(controller.buttonTarget.textContent, "🔊 Read Aloud")

    controller.speak()
    assertEquals(win.speechSynthesis.queue.length, 1)
    assertEquals(controller.buttonTarget.textContent, "⏹ Stop Reading")
    assertEquals(controller.buttonTarget.attributes["aria-pressed"], "true")

    // Second activation stops narration rather than stacking another utterance.
    controller.speak()
    assertEquals(win.speechSynthesis.queue.length, 0)
    assertEquals(controller.buttonTarget.textContent, "🔊 Read Aloud")
    assertEquals(controller.buttonTarget.attributes["aria-pressed"], "false")

    // Third activation replays from the start with exactly one utterance queued.
    controller.speak()
    assertEquals(win.speechSynthesis.queue.length, 1)
    assertEquals(win.speechSynthesis.queue[0].text, "Once upon a time.")
  })
})

Deno.test("starting narration clears speech already queued in the browser", () => {
  const win = supportedWindow()
  withWindow(win, () => {
    win.speechSynthesis.queue.push({ text: "stale" })
    const controller = buildController()
    controller.connect()
    controller.speak()
    assertEquals(win.speechSynthesis.queue.map((u) => u.text), ["Once upon a time."])
  })
})

Deno.test("finishing narration resets the button and ignores stale utterance events", () => {
  const win = supportedWindow()
  withWindow(win, () => {
    const controller = buildController()
    controller.connect()
    controller.speak()
    const first = win.speechSynthesis.queue[0]
    controller.speak() // stop
    controller.speak() // replay
    const second = win.speechSynthesis.queue[0]

    first.onend()
    assertEquals(controller.buttonTarget.textContent, "⏹ Stop Reading")

    second.onend()
    assertEquals(controller.buttonTarget.textContent, "🔊 Read Aloud")
    assertEquals(controller.speaking, false)
  })
})

Deno.test("leaving the story cancels pending narration", () => {
  const win = supportedWindow()
  withWindow(win, () => {
    const controller = buildController()
    controller.connect()
    controller.speak()
    controller.disconnect()
    assertEquals(win.speechSynthesis.queue.length, 0)
    assert(!win.listeners.has("pagehide"))

    controller.connect()
    controller.speak()
    win.listeners.get("pagehide")()
    assertEquals(win.speechSynthesis.queue.length, 0)
    assertEquals(controller.speaking, false)
  })
})

Deno.test("leaving while idle does not cancel speech started elsewhere", () => {
  const win = supportedWindow()
  withWindow(win, () => {
    const controller = buildController()
    controller.connect()
    controller.disconnect()
    assertEquals(win.speechSynthesis.cancels, 0)
  })
})

Deno.test("unsupported browsers get a disabled button and no alert", () => {
  const originalAlert = globalThis.alert
  let alerted = false
  globalThis.alert = () => { alerted = true }
  try {
    withWindow({ addEventListener() {}, removeEventListener() {} }, () => {
      const controller = buildController()
      controller.connect()
      assertEquals(controller.buttonTarget.disabled, true)
      assertEquals(controller.buttonTarget.textContent, "🔇 Read Aloud unavailable")

      controller.speak()
      controller.disconnect()
    })
  } finally {
    globalThis.alert = originalAlert
  }
  assertEquals(alerted, false)
})
