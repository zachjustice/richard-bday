import { assert, assertEquals } from "https://deno.land/std/assert/mod.ts"

async function loadController(name) {
  const source = await Deno.readTextFile(new URL(`../../app/javascript/controllers/${name}`, import.meta.url))
  const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  const { default: ControllerClass } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)
  return ControllerClass
}

const FlashMessagesController = await loadController("flash_messages_controller.js")
const CyclingMessagesController = await loadController("cycling_messages_controller.js")

// Deterministic fake clock replacing setTimeout/setInterval.
function withFakeTimers(fn) {
  const originals = [globalThis.setTimeout, globalThis.clearTimeout, globalThis.setInterval, globalThis.clearInterval]
  let now = 0
  let nextId = 1
  const timers = new Map()
  const schedule = (callback, delay, repeat) => {
    const id = nextId++
    timers.set(id, { callback, at: now + delay, delay, repeat })
    return id
  }
  const clock = {
    pending: () => timers.size,
    tick(ms) {
      const end = now + ms
      for (;;) {
        const due = [...timers.entries()].filter(([, t]) => t.at <= end).sort((a, b) => a[1].at - b[1].at)[0]
        if (!due) break
        const [id, timer] = due
        now = timer.at
        if (timer.repeat) timer.at += Math.max(timer.delay, 1)
        else timers.delete(id)
        timer.callback()
      }
      now = end
    }
  }
  globalThis.setTimeout = (cb, delay = 0) => schedule(cb, delay, false)
  globalThis.setInterval = (cb, delay = 0) => schedule(cb, delay, true)
  globalThis.clearTimeout = globalThis.clearInterval = (id) => { timers.delete(id) }
  try {
    fn(clock)
  } finally {
    [globalThis.setTimeout, globalThis.clearTimeout, globalThis.setInterval, globalThis.clearInterval] = originals
  }
}

function buildFlash(count, autoDismiss = 15000) {
  const container = { removed: 0, remove() { this.removed++ } }
  const messages = []
  for (let i = 0; i < count; i++) {
    const message = {
      style: {},
      removed: 0,
      remove() {
        this.removed++
        const index = messages.indexOf(this)
        if (index !== -1) messages.splice(index, 1)
      }
    }
    messages.push(message)
  }
  const all = [...messages]
  const controller = new FlashMessagesController()
  controller.element = container
  controller.autoDismissValue = autoDismiss
  Object.defineProperty(controller, "messageTargets", { get: () => [...messages] })
  const clickDismiss = (message) => controller.dismiss({ currentTarget: { closest: () => message } })
  return { controller, container, messages: all, clickDismiss }
}

Deno.test("flash messages default to a 15 second expiry", () => {
  assertEquals(new FlashMessagesController().constructor.values.autoDismiss.default, 15000)
})

Deno.test("a notice expires once at the configured interval", () => {
  withFakeTimers((clock) => {
    const { controller, container, messages: [message] } = buildFlash(1, 5000)
    controller.connect()
    clock.tick(4999)
    assertEquals(message.style.opacity, undefined)
    clock.tick(1)
    assertEquals(message.style.opacity, "0")
    assertEquals(message.removed, 0)
    clock.tick(300)
    assertEquals(message.removed, 1)
    assertEquals(container.removed, 1)
    assertEquals(clock.pending(), 0)
  })
})

Deno.test("manual dismissal cancels the expiry and removes the notice once", () => {
  withFakeTimers((clock) => {
    const { controller, container, messages: [first, second], clickDismiss } = buildFlash(2, 5000)
    controller.connect()
    clock.tick(1000)
    clickDismiss(first)
    clickDismiss(first)
    clock.tick(300)
    assertEquals(first.removed, 1)
    assertEquals(container.removed, 0)
    clock.tick(10000)
    assertEquals(first.removed, 1)
    assertEquals(second.removed, 1)
    assertEquals(container.removed, 1)
    assertEquals(clock.pending(), 0)
  })
})

Deno.test("dismissing during the fade-out does not schedule a second removal", () => {
  withFakeTimers((clock) => {
    const { controller, messages: [message], clickDismiss } = buildFlash(1, 5000)
    controller.connect()
    clock.tick(5100)
    clickDismiss(message)
    assertEquals(clock.pending(), 1)
    clock.tick(300)
    assertEquals(message.removed, 1)
    assertEquals(clock.pending(), 0)
  })
})

Deno.test("disconnecting clears expiry and fade timers", () => {
  withFakeTimers((clock) => {
    const { controller, container, messages: [first, second], clickDismiss } = buildFlash(2, 5000)
    controller.connect()
    clickDismiss(first)
    controller.disconnect()
    assertEquals(clock.pending(), 0)
    assertEquals(first.removed, 1)
    clock.tick(60000)
    assertEquals(second.removed, 0)
    assertEquals(container.removed, 0)
    controller.disconnect()
  })
})

function buildCycling(count, interval = 1000) {
  const messages = Array.from({ length: count }, (_, i) => {
    const classes = new Set(i === 0 ? ["active"] : [])
    return { classes, classList: { add: (c) => classes.add(c), remove: (c) => classes.delete(c) } }
  })
  const controller = new CyclingMessagesController()
  controller.intervalValue = interval
  Object.defineProperty(controller, "messageTargets", { get: () => messages })
  const active = () => messages.findIndex((m) => m.classes.has("active"))
  return { controller, messages, active }
}

Deno.test("cycling rotates messages at the configured interval", () => {
  withFakeTimers((clock) => {
    const { controller, active } = buildCycling(3)
    controller.connect()
    clock.tick(999)
    assertEquals(active(), 0)
    clock.tick(1)
    assertEquals(active(), 1)
    clock.tick(2000)
    assertEquals(active(), 0)
    controller.disconnect()
    assertEquals(clock.pending(), 0)
  })
})

Deno.test("empty or single-message lists start no interval", () => {
  withFakeTimers((clock) => {
    for (const count of [0, 1]) {
      const { controller } = buildCycling(count)
      controller.connect()
      assertEquals(clock.pending(), 0)
      clock.tick(5000)
      controller.disconnect()
    }
  })
})

Deno.test("a list that empties while cycling stops its interval", () => {
  withFakeTimers((clock) => {
    const { controller, messages } = buildCycling(2)
    controller.connect()
    assertEquals(clock.pending(), 1)
    messages.length = 0
    clock.tick(1000)
    assertEquals(clock.pending(), 0)
    controller.disconnect()
  })
})

Deno.test("reconnecting does not leave duplicate intervals running", () => {
  withFakeTimers((clock) => {
    const { controller } = buildCycling(3)
    controller.connect()
    controller.connect()
    assertEquals(clock.pending(), 1)
    controller.disconnect()
    assert(controller.timer === null)
    assertEquals(clock.pending(), 0)
  })
})
