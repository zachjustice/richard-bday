import { assert, assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so its lifecycle can be
// exercised without a browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/tutorial_hints_controller.js", import.meta.url))
const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")

async function loadController() {
  // Fresh module per test so the in-memory storage fallback never leaks between tests.
  const { default: TutorialHintsController } = await import(
    `data:text/javascript,${encodeURIComponent(`${controllerSource}\n// ${crypto.randomUUID()}`)}`
  )
  return TutorialHintsController
}

function classList(initial = ["hidden"]) {
  const classes = new Set(initial)
  return {
    add: (name) => classes.add(name),
    remove: (name) => classes.delete(name),
    contains: (name) => classes.has(name)
  }
}

function hint() {
  return {
    classList: classList(),
    style: {},
    querySelector: () => null,
    getBoundingClientRect: () => ({ left: 0, top: 0, width: 100, height: 40 })
  }
}

function memoryLocalStorage(entries = {}) {
  const data = new Map(Object.entries(entries))
  return {
    data,
    getItem: (key) => (data.has(key) ? data.get(key) : null),
    setItem: (key, value) => data.set(key, String(value)),
    removeItem: (key) => data.delete(key)
  }
}

const throwingLocalStorage = {
  getItem() { throw new DOMException("denied", "SecurityError") },
  setItem() { throw new DOMException("denied", "SecurityError") },
  removeItem() { throw new DOMException("denied", "SecurityError") }
}

async function withBrowser(storage, fn) {
  const names = ["document", "window", "setTimeout", "clearTimeout", "localStorage"]
  const originals = names.map((name) => Object.getOwnPropertyDescriptor(globalThis, name))
  let timers = []
  const docListeners = new Map()
  const blank = { getBoundingClientRect: () => ({ left: 200, top: 300, width: 80, height: 20 }) }

  Object.defineProperty(globalThis, "localStorage", { configurable: true, get: () => storage.get() })
  globalThis.window = { innerWidth: 1024, addEventListener() {}, removeEventListener() {} }
  globalThis.document = {
    querySelector: (selector) => (selector === ".game-prompt-answer" ? blank : null),
    addEventListener: (name, handler) => docListeners.set(name, handler),
    removeEventListener: (name, handler) => { if (docListeners.get(name) === handler) docListeners.delete(name) }
  }

  let nextTimerId = 0
  const cleared = new Set()
  globalThis.setTimeout = (callback) => { timers.push({ id: ++nextTimerId, callback }); return nextTimerId }
  globalThis.clearTimeout = (id) => { if (id) cleared.add(id) }
  const flush = () => {
    const pending = timers
    timers = []
    pending.forEach(({ id, callback }) => { if (!cleared.has(id)) callback() })
  }
  const flushAll = () => { for (let i = 0; i < 5 && timers.length; i++) flush() }
  const click = (insideSettings = false) => docListeners.get("click")?.({
    target: { closest: (selector) => (selector === ".settings-modal" && insideSettings ? {} : null) }
  })

  try {
    const Controller = await loadController()
    await fn({ Controller, flushAll, click })
  } finally {
    names.forEach((name, index) => {
      if (originals[index]) {
        Object.defineProperty(globalThis, name, originals[index])
      } else {
        delete globalThis[name]
      }
    })
  }
}

function build(Controller) {
  const controller = new Controller()
  controller.editorAuthenticatedValue = false
  for (const key of ["settings", "music", "finalStory"]) {
    const prop = `${key}HintTarget`
    controller[prop] = hint()
    controller[`has${key.charAt(0).toUpperCase()}${key.slice(1)}HintTarget`] = true
  }
  controller.dismissCheckboxTarget = { checked: false }
  controller.hasDismissCheckboxTarget = true
  return controller
}

const visible = (target) => !target.classList.contains("hidden")

Deno.test("re-enabling hints resets seen flags and restores hints on the current page", async () => {
  const local = memoryLocalStorage({
    blanksies_hints_dismissed: "true",
    blanksies_hint_seen_settings: "true",
    blanksies_hint_seen_music: "true",
    blanksies_hint_seen_final_story: "true"
  })
  await withBrowser({ get: () => local }, ({ Controller, flushAll, click }) => {
    const controller = build(Controller)
    controller.connect()
    controller.finalStoryHintTargetConnected(controller.finalStoryHintTarget)
    flushAll()
    assert(!visible(controller.settingsHintTarget))
    assert(!visible(controller.finalStoryHintTarget))

    controller.updatePreference({ target: { checked: false } })
    assertEquals(local.getItem("blanksies_hints_dismissed"), null)
    assertEquals(local.getItem("blanksies_hint_seen_settings"), null)
    assertEquals(local.getItem("blanksies_hint_seen_music"), null)
    assertEquals(local.getItem("blanksies_hint_seen_final_story"), null)

    flushAll()
    assert(visible(controller.settingsHintTarget))
    assert(visible(controller.musicHintTarget))
    assert(visible(controller.finalStoryHintTarget))

    // Closing the settings modal must not immediately dismiss restored hints.
    click(true)
    assert(visible(controller.settingsHintTarget))
    click(false)
    assert(!visible(controller.settingsHintTarget))
    assertEquals(local.getItem("blanksies_hint_seen_settings"), "true")
    controller.disconnect()
  })
})

Deno.test("re-enabled hints show again on the next visit", async () => {
  const local = memoryLocalStorage({ blanksies_hints_dismissed: "true", blanksies_hint_seen_music: "true" })
  await withBrowser({ get: () => local }, ({ Controller, flushAll }) => {
    const first = build(Controller)
    first.connect()
    first.updatePreference({ target: { checked: false } })
    first.disconnect()

    const next = build(Controller)
    next.connect()
    flushAll()
    assert(visible(next.settingsHintTarget))
    assert(visible(next.musicHintTarget))
    next.disconnect()
  })
})

Deno.test("disabling hints cancels pending hints", async () => {
  const local = memoryLocalStorage()
  await withBrowser({ get: () => local }, ({ Controller, flushAll }) => {
    const controller = build(Controller)
    controller.connect()
    controller.updatePreference({ target: { checked: true } })
    flushAll()
    assert(!visible(controller.settingsHintTarget))
    assertEquals(local.getItem("blanksies_hints_dismissed"), "true")
    controller.disconnect()
  })
})

Deno.test("unavailable storage does not interrupt hints or preferences", async () => {
  // Accessing window.localStorage itself throws in some sandboxed browsers.
  await withBrowser({ get: () => { throw new DOMException("denied", "SecurityError") } }, ({ Controller, flushAll, click }) => {
    const controller = build(Controller)
    controller.connect()
    flushAll()
    assert(visible(controller.settingsHintTarget))

    click(false)
    assert(!visible(controller.settingsHintTarget))

    controller.updatePreference({ target: { checked: true } })
    controller.syncCheckbox()
    assertEquals(controller.dismissCheckboxTarget.checked, true)

    controller.updatePreference({ target: { checked: false } })
    controller.syncCheckbox()
    assertEquals(controller.dismissCheckboxTarget.checked, false)
    flushAll()
    assert(visible(controller.settingsHintTarget))
    controller.disconnect()
  })

  await withBrowser({ get: () => throwingLocalStorage }, ({ Controller, flushAll }) => {
    const controller = build(Controller)
    controller.connect()
    controller.updatePreference({ target: { checked: false } })
    flushAll()
    assert(visible(controller.musicHintTarget))
    controller.disconnect()
  })
})
