import { assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so its lifecycle can be
// exercised without a browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/konami_controller.js", import.meta.url))
const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
const { default: KonamiController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

const SEQUENCE = ["ArrowUp", "ArrowUp", "ArrowDown", "ArrowDown", "ArrowLeft", "ArrowRight", "ArrowLeft", "ArrowRight", "b", "a"]

function fakeElement(tagName) {
  const listeners = new Map()
  const element = {
    tagName,
    children: [],
    parent: null,
    className: "",
    textContent: "",
    style: { setProperty() {} },
    classList: {
      names: new Set(),
      add(name) { this.names.add(name) },
      contains(name) { return this.names.has(name) }
    },
    setAttribute() {},
    appendChild(child) { child.parent = element; element.children.push(child); return child },
    remove() {
      if (!element.parent) return
      element.parent.children = element.parent.children.filter((child) => child !== element)
      element.parent = null
    },
    querySelector(selector) {
      return element.children.find((child) => `.${child.className}` === selector) || null
    },
    addEventListener(name, handler) { listeners.set(name, handler) },
    click() { listeners.get("click")?.() },
    getContext() {
      return { fillRect() {}, beginPath() {}, arc() {}, fill() {} }
    }
  }
  return element
}

// Install a fake document, window and timer clock, run the test body, then
// report any effects still scheduled so leaks fail the test.
function withBrowser(fn) {
  const keyListeners = new Set()
  const resizeListeners = new Set()
  const timers = new Map()
  const frames = new Map()
  let nextId = 1
  let now = 0

  const body = fakeElement("body")
  const browser = {
    body,
    keyListeners,
    resizeListeners,
    frames,
    timers,
    press(keys) {
      for (const key of keys) for (const listener of [...keyListeners]) listener({ key })
    },
    overlays() { return body.children.filter((child) => child.className === "konami-overlay") },
    advance(ms) {
      const until = now + ms
      for (;;) {
        const due = [...timers.entries()]
          .filter(([, timer]) => timer.at <= until)
          .sort(([, a], [, b]) => a.at - b.at)[0]
        if (!due) break
        const [id, timer] = due
        now = timer.at
        if (timer.every) timer.at += timer.every
        else timers.delete(id)
        timer.callback()
      }
      now = until
    }
  }

  const saved = {
    document: globalThis.document,
    window: globalThis.window,
    setTimeout: globalThis.setTimeout,
    clearTimeout: globalThis.clearTimeout,
    setInterval: globalThis.setInterval,
    clearInterval: globalThis.clearInterval,
    requestAnimationFrame: globalThis.requestAnimationFrame,
    cancelAnimationFrame: globalThis.cancelAnimationFrame
  }

  globalThis.document = {
    body,
    createElement: fakeElement,
    addEventListener(name, handler) { if (name === "keydown") keyListeners.add(handler) },
    removeEventListener(name, handler) { if (name === "keydown") keyListeners.delete(handler) }
  }
  globalThis.window = {
    innerWidth: 800,
    innerHeight: 600,
    addEventListener(name, handler) { if (name === "resize") resizeListeners.add(handler) },
    removeEventListener(name, handler) { if (name === "resize") resizeListeners.delete(handler) }
  }
  globalThis.setTimeout = (callback, ms) => { timers.set(nextId, { callback, at: now + ms }); return nextId++ }
  globalThis.clearTimeout = (id) => timers.delete(id)
  globalThis.setInterval = (callback, ms) => { timers.set(nextId, { callback, at: now + ms, every: ms }); return nextId++ }
  globalThis.clearInterval = (id) => timers.delete(id)
  globalThis.requestAnimationFrame = (callback) => { frames.set(nextId, callback); return nextId++ }
  globalThis.cancelAnimationFrame = (id) => frames.delete(id)

  try {
    fn(browser)
  } finally {
    Object.assign(globalThis, saved)
  }
}

function assertNoEffects(browser) {
  assertEquals(browser.overlays().length, 0)
  assertEquals(browser.timers.size, 0)
  assertEquals(browser.frames.size, 0)
  assertEquals(browser.resizeListeners.size, 0)
}

Deno.test("repeated triggers while the celebration is showing keep a single overlay", () => {
  withBrowser((browser) => {
    const controller = new KonamiController()
    controller.connect()

    browser.press(SEQUENCE)
    browser.press(SEQUENCE)
    browser.press(SEQUENCE)
    assertEquals(browser.overlays().length, 1)
    assertEquals(browser.frames.size, 1)
    assertEquals(browser.resizeListeners.size, 1)

    controller.disconnect()
  })
})

Deno.test("clicking to dismiss cleans up every effect and allows a later activation", () => {
  withBrowser((browser) => {
    const controller = new KonamiController()
    controller.connect()

    browser.press(SEQUENCE)
    const first = browser.overlays()[0]
    first.click()
    first.click()
    assertEquals(first.classList.contains("konami-overlay--dismissing"), true)

    // A trigger during the fade does not stack a second overlay.
    browser.press(SEQUENCE)
    assertEquals(browser.overlays(), [first])

    browser.advance(400)
    assertNoEffects(browser)

    browser.press(SEQUENCE)
    assertEquals(browser.overlays().length, 1)
    assertEquals(browser.overlays()[0] === first, false)

    controller.disconnect()
    assertNoEffects(browser)
  })
})

Deno.test("auto-dismiss cleans up every effect and allows a later activation", () => {
  withBrowser((browser) => {
    const controller = new KonamiController()
    controller.connect()

    browser.press(SEQUENCE)
    browser.advance(8000)
    assertEquals(browser.overlays()[0].classList.contains("konami-overlay--dismissing"), true)
    browser.advance(400)
    assertNoEffects(browser)

    browser.press(SEQUENCE)
    assertEquals(browser.overlays().length, 1)
    controller.disconnect()
    assertNoEffects(browser)
  })
})

Deno.test("navigating away cleans up effects and the reconnected controller can activate again", () => {
  withBrowser((browser) => {
    const controller = new KonamiController()
    controller.connect()

    browser.press(SEQUENCE)
    controller.disconnect()
    assertNoEffects(browser)
    assertEquals(browser.keyListeners.size, 0)

    // Keys pressed while disconnected are ignored.
    browser.press(SEQUENCE)
    assertEquals(browser.overlays().length, 0)

    controller.connect()
    browser.press(SEQUENCE)
    assertEquals(browser.overlays().length, 1)
    controller.disconnect()
    assertNoEffects(browser)
  })
})

Deno.test("a fade interrupted by navigation does not remove an overlay activated after reconnecting", () => {
  withBrowser((browser) => {
    const controller = new KonamiController()
    controller.connect()

    browser.press(SEQUENCE)
    browser.overlays()[0].click()
    controller.disconnect()
    assertNoEffects(browser)

    controller.connect()
    browser.press(SEQUENCE)
    const next = browser.overlays()[0]
    browser.advance(400)
    assertEquals(browser.overlays(), [next])
    assertEquals(next.classList.contains("konami-overlay--dismissing"), false)

    controller.disconnect()
    assertNoEffects(browser)
  })
})
