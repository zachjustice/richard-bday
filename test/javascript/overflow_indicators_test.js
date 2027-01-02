import { assertEquals } from "https://deno.land/std/assert/mod.ts"

async function loadController(file) {
  const source = await Deno.readTextFile(new URL(`../../app/javascript/controllers/${file}`, import.meta.url))
  const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  return (await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)).default
}

const ScrollFadeController = await loadController("scroll_fade_controller.js")
const ExpandListController = await loadController("expand_list_controller.js")

class FakeClassList {
  constructor(names = []) { this.set = new Set(names) }
  contains(name) { return this.set.has(name) }
  add(name) { this.set.add(name) }
  remove(name) { this.set.delete(name) }
  toggle(name, force) {
    const on = force === undefined ? !this.set.has(name) : force
    on ? this.set.add(name) : this.set.delete(name)
    return on
  }
}

function fakeElement(props = {}) {
  const listeners = new Map()
  return {
    attrs: new Map(),
    classList: new FakeClassList(props.classes),
    children: [],
    textContent: "",
    scrollTop: 0, scrollLeft: 0, scrollHeight: 100, clientHeight: 100, scrollWidth: 100, clientWidth: 100,
    ...props,
    listeners,
    addEventListener(name, fn) { listeners.set(name, fn) },
    removeEventListener(name, fn) { if (listeners.get(name) === fn) listeners.delete(name) },
    toggleAttribute(name, force) { force ? this.attrs.set(name, "") : this.attrs.delete(name) },
    setAttribute(name, value) { this.attrs.set(name, String(value)) },
    hasAttribute(name) { return this.attrs.has(name) }
  }
}

function withBrowserStubs(fn) {
  const keys = ["window", "requestAnimationFrame", "cancelAnimationFrame", "ResizeObserver", "MutationObserver"]
  const originals = keys.map((k) => globalThis[k])
  const frames = []
  const resizeObservers = []
  const mutationObservers = []
  const windowListeners = new Map()
  globalThis.window = {
    addEventListener(name, fn) { windowListeners.set(name, fn) },
    removeEventListener(name, fn) { if (windowListeners.get(name) === fn) windowListeners.delete(name) }
  }
  globalThis.requestAnimationFrame = (cb) => { frames.push(cb); return frames.length }
  globalThis.cancelAnimationFrame = () => { frames.length = 0 }
  globalThis.ResizeObserver = class {
    constructor(cb) { this.cb = cb; this.observed = new Set(); resizeObservers.push(this) }
    observe(el) { this.observed.add(el) }
    disconnect() { this.observed.clear() }
    fire() { this.cb([]) }
  }
  globalThis.MutationObserver = class {
    constructor(cb) { this.cb = cb; this.target = null; mutationObservers.push(this) }
    observe(el, options) { this.target = el; this.options = options }
    disconnect() { this.target = null }
    fire() { if (this.target) this.cb([]) }
  }
  const flushFrames = () => { while (frames.length) frames.shift()() }
  try {
    return fn({ flushFrames, resizeObservers, mutationObservers, windowListeners, frames })
  } finally {
    keys.forEach((k, i) => { globalThis[k] = originals[i] })
  }
}

function buildScrollFade(scrollEl) {
  const controller = new ScrollFadeController()
  controller.element = scrollEl
  controller.hasScrollableTarget = true
  controller.scrollableTarget = scrollEl
  controller.hasLeftFadeTarget = true
  controller.leftFadeTarget = fakeElement()
  controller.hasRightFadeTarget = true
  controller.rightFadeTarget = fakeElement()
  return controller
}

Deno.test("scroll-fade refreshes edge indicators on resize without scrolling", () => {
  withBrowserStubs(({ flushFrames, resizeObservers, windowListeners }) => {
    const scrollEl = fakeElement({ scrollWidth: 100, clientWidth: 100 })
    const controller = buildScrollFade(scrollEl)
    controller.connect()
    assertEquals(controller.rightFadeTarget.classList.contains("opacity-0"), true)
    assertEquals(scrollEl.hasAttribute("data-scroll-right"), true)

    // Container shrinks so content now overflows horizontally.
    scrollEl.clientWidth = 60
    resizeObservers[0].fire()
    flushFrames()
    assertEquals(controller.rightFadeTarget.classList.contains("opacity-0"), false)
    assertEquals(scrollEl.hasAttribute("data-scroll-right"), false)

    // Window widens again; the fade hides without a scroll event.
    scrollEl.clientWidth = 100
    windowListeners.get("resize")()
    flushFrames()
    assertEquals(controller.rightFadeTarget.classList.contains("opacity-0"), true)
    controller.disconnect()
  })
})

Deno.test("scroll-fade refreshes vertical indicators when live content is added", () => {
  withBrowserStubs(({ flushFrames, resizeObservers, mutationObservers }) => {
    const scrollEl = fakeElement({ scrollHeight: 100, clientHeight: 100 })
    const controller = buildScrollFade(scrollEl)
    controller.connect()
    assertEquals(scrollEl.hasAttribute("data-scroll-bottom"), true)
    assertEquals(mutationObservers[0].options.childList, true)
    assertEquals(mutationObservers[0].options.subtree, true)

    // A broadcast appends a new row and grows the content.
    const row = fakeElement()
    scrollEl.children.push(row)
    scrollEl.scrollHeight = 180
    mutationObservers[0].fire()
    flushFrames()
    assertEquals(scrollEl.hasAttribute("data-scroll-bottom"), false)
    assertEquals(scrollEl.hasAttribute("data-scroll-top"), true)
    // New children are watched so later size changes also refresh.
    assertEquals(resizeObservers[0].observed.has(row), true)

    // Row removed again: bottom fade clears.
    scrollEl.scrollHeight = 100
    mutationObservers[0].fire()
    flushFrames()
    assertEquals(scrollEl.hasAttribute("data-scroll-bottom"), true)
    controller.disconnect()
  })
})

Deno.test("scroll-fade coalesces updates and cleans up on disconnect", () => {
  withBrowserStubs(({ frames, resizeObservers, mutationObservers, windowListeners }) => {
    const scrollEl = fakeElement()
    const controller = buildScrollFade(scrollEl)
    controller.connect()
    resizeObservers[0].fire()
    resizeObservers[0].fire()
    mutationObservers[0].fire()
    assertEquals(frames.length, 1)
    controller.disconnect()
    assertEquals(frames.length, 0)
    assertEquals(windowListeners.has("resize"), false)
    assertEquals(scrollEl.listeners.has("scroll"), false)
    assertEquals(mutationObservers[0].target, null)
  })
})

function buildExpandList(itemCount) {
  const items = Array.from({ length: itemCount }, () => ({}))
  const overflow = fakeElement({ classes: ["hidden"] })
  overflow.items = items
  overflow.querySelectorAll = (selector) => (selector === "li" ? overflow.items : [])
  const button = fakeElement({ textContent: `\n  see ${itemCount} more...\n` })
  const controller = new ExpandListController()
  controller.hasOverflowTarget = true
  controller.overflowTarget = overflow
  controller.hasToggleButtonTarget = true
  controller.toggleButtonTarget = button
  return { controller, overflow, button }
}

Deno.test("expand-list keeps the hidden count across expand and collapse", () => {
  withBrowserStubs(() => {
    const { controller, overflow, button } = buildExpandList(3)
    controller.connect()
    assertEquals(button.textContent, "\n  see 3 more...\n")
    assertEquals(button.attrs.get("aria-expanded"), "false")

    controller.toggle()
    assertEquals(overflow.classList.contains("hidden"), false)
    assertEquals(button.textContent, "show less")
    assertEquals(button.attrs.get("aria-expanded"), "true")

    controller.toggle()
    assertEquals(overflow.classList.contains("hidden"), true)
    assertEquals(button.textContent, "see 3 more...")

    controller.toggle()
    controller.toggle()
    assertEquals(button.textContent, "see 3 more...")
    controller.disconnect()
  })
})

Deno.test("expand-list refreshes the hidden count when overflow items change", () => {
  withBrowserStubs(({ mutationObservers }) => {
    const { controller, overflow, button } = buildExpandList(2)
    controller.connect()
    overflow.items.push({}, {})
    mutationObservers[0].fire()
    assertEquals(button.textContent, "see 4 more...")

    controller.toggle()
    overflow.items.pop()
    mutationObservers[0].fire()
    assertEquals(button.textContent, "show less")
    controller.toggle()
    assertEquals(button.textContent, "see 3 more...")
    controller.disconnect()
    assertEquals(mutationObservers[0].target, null)
  })
})

Deno.test("expand-list is a no-op without overflow targets", () => {
  withBrowserStubs(({ mutationObservers }) => {
    const controller = new ExpandListController()
    controller.hasOverflowTarget = false
    controller.hasToggleButtonTarget = false
    controller.connect()
    controller.toggle()
    controller.disconnect()
    assertEquals(mutationObservers.length, 0)
  })
})
