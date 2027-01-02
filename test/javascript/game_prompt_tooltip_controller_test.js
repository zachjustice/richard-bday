import { assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base and fake DOM so hover
// intent during delayed loading can be exercised without a browser.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/game_prompt_tooltip_controller.js", import.meta.url))
const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
const { default: GamePromptTooltipController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

class FakeElement {
  constructor() {
    this.id = ""
    this.children = []
    this.parent = null
    this.style = {}
    this.listeners = {}
    this.classes = new Set()
    this.classList = {
      add: (name) => this.classes.add(name),
      remove: (name) => this.classes.delete(name),
      contains: (name) => this.classes.has(name)
    }
  }

  set className(value) { this.classes = new Set(value.split(/\s+/).filter(Boolean)) }
  set innerHTML(_value) { this.children = [] }
  get isConnected() { return this.parent === fakeBody || this.parent?.isConnected === true }
  get hidden() { return this.classes.has("hidden") }

  addEventListener(name, handler) { this.listeners[name] = handler }
  appendChild(child) { child.parent = this; this.children.push(child); return child }
  remove() {
    if (this.parent) this.parent.children = this.parent.children.filter((child) => child !== this)
    this.parent = null
  }
  contains(node) { return node === this || this.children.some((child) => child.contains(node)) }
  querySelector(selector) {
    if (selector === ".tooltip-content") return this.children.find((child) => child.classes.has("tooltip-content")) || null
    return null
  }
  getBoundingClientRect() { return { width: 100, height: 50 } }
}

const fakeBody = new FakeElement()

function deferred() {
  let resolve, reject
  const promise = new Promise((res, rej) => { resolve = res; reject = rej })
  return { promise, resolve, reject }
}

const okResponse = { ok: true, text: async () => "<div class='tooltip-content'>details</div>" }
const flush = () => new Promise((resolve) => setTimeout(resolve, 0))
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

async function withFakeDom(fn) {
  const originals = {
    document: globalThis.document,
    window: globalThis.window,
    DOMParser: globalThis.DOMParser,
    fetch: globalThis.fetch
  }
  const requests = []
  fakeBody.children = []
  globalThis.document = {
    body: fakeBody,
    createElement: () => new FakeElement(),
    querySelector: (selector) => fakeBody.children.find((child) => `#${child.id}` === selector) || null
  }
  globalThis.window = { innerWidth: 1000, innerHeight: 800, addEventListener() {}, removeEventListener() {} }
  globalThis.DOMParser = class {
    parseFromString(html) {
      return {
        querySelector: () => {
          if (!html.includes("tooltip-content")) return null
          const content = new FakeElement()
          content.className = "tooltip-content"
          return content
        }
      }
    }
  }
  globalThis.fetch = () => {
    const request = deferred()
    requests.push(request)
    return request.promise
  }

  try {
    await fn(requests)
  } finally {
    Object.assign(globalThis, originals)
  }
}

function buildController() {
  const controller = new GamePromptTooltipController()
  controller.gamePromptIdValue = "7"
  controller.urlValue = "/game_prompts/7/tooltip"
  controller.element = fakeBody.appendChild(new FakeElement())
  controller.connect()
  return controller
}

const hover = { clientX: 200, clientY: 300 }

Deno.test("a stationary hover shows the tooltip once delayed content arrives", async () => {
  await withFakeDom(async (requests) => {
    const controller = buildController()
    controller.show(hover)
    assertEquals(controller.tooltipFrame.hidden, true)

    requests[0].resolve(okResponse)
    await flush()

    assertEquals(requests.length, 1)
    assertEquals(controller.tooltipFrame.hidden, false)
    assertEquals(controller.tooltipFrame.style.left, "212px")
    assertEquals(controller.tooltipFrame.style.top, "300px")
    controller.disconnect()
  })
})

Deno.test("leaving before content arrives cancels the pending display", async () => {
  await withFakeDom(async (requests) => {
    const controller = buildController()
    controller.show(hover)
    controller.hide()

    requests[0].resolve(okResponse)
    await flush()
    await wait(100)

    assertEquals(controller.tooltipReady, true)
    assertEquals(controller.tooltipFrame.hidden, true)

    controller.show(hover)
    assertEquals(controller.tooltipFrame.hidden, false)
    controller.disconnect()
  })
})

Deno.test("a failed request is retried on the next hover", async () => {
  await withFakeDom(async (requests) => {
    const controller = buildController()
    controller.show(hover)
    requests[0].resolve({ ok: false, text: async () => "" })
    await flush()
    assertEquals(controller.tooltipFrame.hidden, true)
    controller.hide()

    controller.show(hover)
    assertEquals(requests.length, 2)
    requests[1].resolve(okResponse)
    await flush()
    assertEquals(controller.tooltipFrame.hidden, false)
    controller.disconnect()
  })
})

Deno.test("a rejected request is retried on the next hover", async () => {
  await withFakeDom(async (requests) => {
    const controller = buildController()
    const originalError = console.error
    console.error = () => {}
    try {
      controller.show(hover)
      requests[0].reject(new Error("offline"))
      await flush()
    } finally {
      console.error = originalError
    }
    controller.show(hover)
    assertEquals(requests.length, 2)
    requests[1].resolve(okResponse)
    await flush()
    assertEquals(controller.tooltipFrame.hidden, false)
    controller.disconnect()
  })
})

Deno.test("a tooltip detached during loading stays closed", async () => {
  await withFakeDom(async (requests) => {
    const controller = buildController()
    controller.show(hover)
    const frame = controller.tooltipFrame
    controller.disconnect()

    requests[0].resolve(okResponse)
    await flush()

    assertEquals(frame.hidden, true)
    assertEquals(frame.isConnected, false)
    assertEquals(controller.tooltipReady, false)
  })
})

Deno.test("a reconnected controller ignores a stale earlier request", async () => {
  await withFakeDom(async (requests) => {
    const controller = buildController()
    controller.show(hover)
    controller.disconnect()
    controller.connect()
    controller.show(hover)
    assertEquals(requests.length, 2)

    requests[0].resolve(okResponse)
    await flush()
    assertEquals(controller.tooltipFrame.hidden, true)

    requests[1].resolve(okResponse)
    await flush()
    assertEquals(controller.tooltipFrame.hidden, false)
    controller.disconnect()
  })
})
