import { assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so it can run without a
// browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/copy_code_controller.js", import.meta.url))
const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
const { default: CopyCodeController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

const flush = () => new Promise((resolve) => queueMicrotask(() => setTimeout(resolve, 0)))

async function withBrowser({ clipboard, execCommand }, fn) {
  const saved = {
    navigator: Object.getOwnPropertyDescriptor(globalThis, "navigator"),
    document: globalThis.document,
    setTimeout: globalThis.setTimeout,
    clearTimeout: globalThis.clearTimeout,
    consoleError: console.error
  }
  const realSetTimeout = globalThis.setTimeout
  const timers = new Map()
  let nextTimer = 1
  const body = { children: [], appendChild(el) { this.children.push(el) }, removeChild(el) { this.children = this.children.filter((c) => c !== el) } }
  const errors = []

  Object.defineProperty(globalThis, "navigator", { value: { clipboard }, configurable: true })
  globalThis.document = {
    body,
    createElement: () => ({ style: {}, select() {} }),
    execCommand
  }
  // Controller timers are captured; real timers remain available to flush().
  globalThis.setTimeout = (cb, ms) => {
    if (ms === 0) return realSetTimeout(cb, 0)
    const id = nextTimer++
    timers.set(id, cb)
    return id
  }
  globalThis.clearTimeout = (id) => timers.delete(id)
  console.error = (...args) => errors.push(args)

  const runTimers = () => {
    const pending = [...timers.values()]
    timers.clear()
    pending.forEach((cb) => cb())
  }

  try {
    await fn({ timers, runTimers, body, errors })
  } finally {
    Object.defineProperty(globalThis, "navigator", saved.navigator)
    globalThis.document = saved.document
    globalThis.setTimeout = saved.setTimeout
    globalThis.clearTimeout = saved.clearTimeout
    console.error = saved.consoleError
  }
}

function buildButton() {
  return { textContent: "ABCD", dataset: { roomCode: "ABCD" }, style: { background: "" } }
}

function buildController() {
  const controller = new CopyCodeController()
  controller.connect?.()
  return controller
}

Deno.test("a rejected fallback copy shows no success indicator", async () => {
  await withBrowser({
    clipboard: { writeText: () => Promise.reject(new Error("blocked by permissions policy")) },
    execCommand: () => false
  }, async ({ timers, body, errors }) => {
    const button = buildButton()
    buildController().copy({ currentTarget: button })
    await flush()

    assertEquals(button.textContent, "ABCD")
    assertEquals(button.style.background, "")
    assertEquals(timers.size, 0)
    assertEquals(body.children.length, 0)
    assertEquals(errors.length, 1)
  })
})

Deno.test("a throwing fallback copy shows no success indicator and cleans up", async () => {
  await withBrowser({
    clipboard: undefined,
    execCommand: () => { throw new Error("unsupported") }
  }, async ({ body, errors }) => {
    const button = buildButton()
    buildController().copy({ currentTarget: button })
    await flush()

    assertEquals(button.textContent, "ABCD")
    assertEquals(body.children.length, 0)
    assertEquals(errors.length, 1)
  })
})

Deno.test("a successful fallback copy shows the confirmation", async () => {
  await withBrowser({ clipboard: undefined, execCommand: () => true }, async ({ runTimers }) => {
    const button = buildButton()
    buildController().copy({ currentTarget: button })
    await flush()

    assertEquals(button.textContent, "✓")
    runTimers()
    assertEquals(button.textContent, "ABCD")
    assertEquals(button.style.background, "")
  })
})

Deno.test("rapid copies restore the original label once", async () => {
  await withBrowser({ clipboard: { writeText: () => Promise.resolve() }, execCommand: () => false }, async ({ timers, runTimers }) => {
    const button = buildButton()
    const controller = buildController()

    controller.copy({ currentTarget: button })
    await flush()
    controller.copy({ currentTarget: button })
    await flush()
    controller.copy({ currentTarget: button })
    await flush()

    assertEquals(button.textContent, "✓")
    assertEquals(timers.size, 1)

    let restores = 0
    const descriptor = { get: () => label, set: (value) => { if (value === "ABCD") restores++; label = value } }
    let label = button.textContent
    Object.defineProperty(button, "textContent", descriptor)

    runTimers()
    assertEquals(button.textContent, "ABCD")
    assertEquals(restores, 1)
    assertEquals(button.style.background, "")
    assertEquals(timers.size, 0)
  })
})
