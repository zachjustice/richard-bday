import { assert, assertEquals, assertFalse } from "https://deno.land/std/assert/mod.ts"

const stateUrl = new URL("../../app/javascript/lib/audience_qr_state.js", import.meta.url)
const { isDismissed, setDismissed, resetDismissalMemory } = await import(stateUrl.href)

// Load the controller with a minimal Stimulus base and the same state module
// instance so its lifecycle can be exercised without a browser.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/audience_qr_controller.js", import.meta.url))
const controllerSource = source
  .replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  .replace('from "lib/audience_qr_state"', `from "${stateUrl.href}"`)
const { default: AudienceQrController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

function throwingStorage() {
  return {
    getItem() { throw new DOMException("denied", "SecurityError") },
    setItem() { throw new DOMException("denied", "SecurityError") },
    removeItem() { throw new DOMException("denied", "SecurityError") }
  }
}

function memoryStorage() {
  const data = new Map()
  return {
    data,
    getItem: (k) => (data.has(k) ? data.get(k) : null),
    setItem: (k, v) => data.set(k, String(v)),
    removeItem: (k) => data.delete(k)
  }
}

function fakeImage() {
  const attrs = new Map()
  return {
    isConnected: true,
    getAttribute: (name) => attrs.get(name) ?? null,
    set src(value) { attrs.set("src", value) },
    get src() { return attrs.get("src") ?? "" }
  }
}

function fakeElement() {
  const attrs = new Set()
  return {
    isConnected: true,
    style: { display: "" },
    setAttribute: (name) => attrs.add(name),
    removeAttribute: (name) => attrs.delete(name),
    hasAttribute: (name) => attrs.has(name)
  }
}

function deferred() {
  let resolve, reject
  const promise = new Promise((res, rej) => { resolve = res; reject = rej })
  return { promise, resolve, reject }
}

const fakeQrLibrary = {
  Byte: class { constructor(text) { this.text = text } },
  Encoder: class {
    encode(byte) { return { toDataURL: () => `data:qr,${byte.text}` } }
  }
}

async function withBrowser(storage, fn) {
  const originals = {
    window: globalThis.window,
    sessionStorage: Object.getOwnPropertyDescriptor(globalThis, "sessionStorage"),
    CustomEvent: globalThis.CustomEvent,
    warn: console.warn
  }
  const events = []
  globalThis.window = {
    location: { origin: "https://example.test" },
    dispatchEvent: (event) => events.push({ type: event.type, roomCode: event.detail?.roomCode })
  }
  Object.defineProperty(globalThis, "sessionStorage", {
    configurable: true,
    get() {
      if (storage === "unavailable") throw new DOMException("denied", "SecurityError")
      return storage
    }
  })
  console.warn = () => {}
  resetDismissalMemory()
  try {
    await fn(events)
  } finally {
    globalThis.window = originals.window
    if (originals.sessionStorage) {
      Object.defineProperty(globalThis, "sessionStorage", originals.sessionStorage)
    } else {
      delete globalThis.sessionStorage
    }
    console.warn = originals.warn
    resetDismissalMemory()
  }
}

function buildController(roomCode, loader = () => Promise.resolve(fakeQrLibrary)) {
  const controller = new AudienceQrController()
  controller.roomCodeValue = roomCode
  controller.element = fakeElement()
  controller.hasImageTarget = true
  controller.imageTarget = fakeImage()
  controller.retryButton = { hidden: true }
  controller.hasRetryTarget = true
  controller.retryTarget = controller.retryButton
  controller.loadQrLibrary = loader
  return controller
}

Deno.test("dismissal state survives storage that throws on every access", () => {
  resetDismissalMemory()
  const storage = throwingStorage()
  assertFalse(isDismissed("abcd", storage))
  setDismissed("abcd", true, storage)
  assert(isDismissed("abcd", storage))
  assertFalse(isDismissed("wxyz", storage))
  setDismissed("abcd", false, storage)
  assertFalse(isDismissed("abcd", storage))
  resetDismissalMemory()
})

Deno.test("dismissal state persists to working storage per room", () => {
  resetDismissalMemory()
  const storage = memoryStorage()
  setDismissed("abcd", true, storage)
  assertEquals(storage.data.get("audience_qr_dismissed_abcd"), "1")
  resetDismissalMemory()
  assert(isDismissed("abcd", storage))
  assertFalse(isDismissed("wxyz", storage))
  setDismissed("abcd", false, storage)
  assertFalse(storage.data.has("audience_qr_dismissed_abcd"))
  resetDismissalMemory()
})

Deno.test("dismiss and restore work per room when sessionStorage is unavailable", async () => {
  await withBrowser("unavailable", async (events) => {
    const a = buildController("abcd")
    const b = buildController("wxyz")
    a.connect()
    b.connect()
    await a.pending?.promise
    await b.pending?.promise

    a.dismiss()
    assertEquals(a.element.style.display, "none")
    assertEquals(events.at(-1), { type: "audience-qr-dismissed", roomCode: "abcd" })

    // A restore for another room leaves this card dismissed.
    a.restore({ detail: { roomCode: "wxyz" } })
    b.restore({ detail: { roomCode: "wxyz" } })
    assertEquals(a.element.style.display, "none")

    // Reconnecting (e.g. a Turbo navigation) keeps the per-room dismissal.
    a.disconnect()
    a.connect()
    assertEquals(a.element.style.display, "none")

    a.restore({ detail: { roomCode: "abcd" } })
    assertEquals(a.element.style.display, "")
    assertEquals(events.at(-1), { type: "audience-qr-restored", roomCode: "abcd" })
  })
})

Deno.test("sync re-announces the state for a share button that connected late", async () => {
  await withBrowser(memoryStorage(), async (events) => {
    const a = buildController("abcd")
    a.connect()
    a.dismiss()
    events.length = 0
    a.sync({ detail: { roomCode: "wxyz" } })
    assertEquals(events, [])
    a.sync({ detail: { roomCode: "abcd" } })
    assertEquals(events, [{ type: "audience-qr-dismissed", roomCode: "abcd" }])
  })
})

Deno.test("a late library load is ignored once the view is detached", async () => {
  await withBrowser(memoryStorage(), async () => {
    const load = deferred()
    const controller = buildController("abcd", () => load.promise)
    controller.connect()
    const pending = controller.pending.promise
    const oldImage = controller.imageTarget
    controller.disconnect()
    oldImage.isConnected = false
    load.resolve(fakeQrLibrary)
    assertFalse(await pending)
    assertEquals(oldImage.getAttribute("src"), null)
  })
})

Deno.test("a late load for a replaced image does not write to the new view", async () => {
  await withBrowser(memoryStorage(), async () => {
    const first = deferred()
    const loads = [first.promise, Promise.resolve(fakeQrLibrary)]
    const controller = buildController("abcd", () => loads.shift())
    controller.connect()
    const stale = controller.pending.promise
    controller.disconnect()
    controller.imageTarget = fakeImage()
    controller.connect()
    assert(await controller.pending.promise)
    const freshSrc = controller.imageTarget.getAttribute("src")
    assertEquals(freshSrc, "data:qr,https://example.test/abcd")
    first.resolve({ Byte: fakeQrLibrary.Byte, Encoder: class { encode() { return { toDataURL: () => "stale" } } } })
    assertFalse(await stale)
    assertEquals(controller.imageTarget.getAttribute("src"), freshSrc)
  })
})

Deno.test("a failed load shows retry and a retry can succeed", async () => {
  await withBrowser(memoryStorage(), async () => {
    let attempts = 0
    const controller = buildController("abcd", () => {
      attempts += 1
      return attempts === 1 ? Promise.reject(new Error("network")) : Promise.resolve(fakeQrLibrary)
    })
    controller.connect()
    assertFalse(await controller.pending.promise)
    assertEquals(controller.pending, null)
    assertFalse(controller.retryButton.hidden)
    assert(controller.element.hasAttribute("data-audience-qr-failed"))
    assertEquals(controller.imageTarget.getAttribute("src"), null)

    assert(await controller.retry())
    assertEquals(attempts, 2)
    assert(controller.retryButton.hidden)
    assertFalse(controller.element.hasAttribute("data-audience-qr-failed"))
    assertEquals(controller.imageTarget.getAttribute("src"), "data:qr,https://example.test/abcd")
  })
})

Deno.test("restoring after a failed load retries generation", async () => {
  await withBrowser(memoryStorage(), async () => {
    let attempts = 0
    const controller = buildController("abcd", () => {
      attempts += 1
      return attempts === 1 ? Promise.reject(new Error("network")) : Promise.resolve(fakeQrLibrary)
    })
    controller.connect()
    await controller.pending.promise
    controller.dismiss()
    controller.restore({ detail: { roomCode: "abcd" } })
    assert(await controller.pending.promise)
    assertEquals(controller.imageTarget.getAttribute("src"), "data:qr,https://example.test/abcd")
  })
})

Deno.test("concurrent generate calls share one load", async () => {
  await withBrowser(memoryStorage(), async () => {
    let attempts = 0
    const controller = buildController("abcd", () => { attempts += 1; return Promise.resolve(fakeQrLibrary) })
    controller.connect()
    const again = controller.generateQrCode()
    assert(await again)
    assertEquals(attempts, 1)
  })
})
