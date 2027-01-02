import { assertEquals } from "https://deno.land/std/assert/mod.ts"
import { stepIndex, optionAt } from "../../app/javascript/lib/list_navigation.js"

const stimulusImport = 'import { Controller } from "@hotwired/stimulus"'

async function loadController(file) {
  const source = await Deno.readTextFile(new URL(`../../app/javascript/controllers/${file}`, import.meta.url))
  const controllerSource = source
    .replace(stimulusImport, "class Controller {}")
    .replace('from "lib/list_navigation"', `from "${new URL("../../app/javascript/lib/list_navigation.js", import.meta.url)}"`)
  return (await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)).default
}

const SearchController = await loadController("search_controller.js")
const MultiSelectController = await loadController("multi_select_controller.js")

// --- list navigation helpers -------------------------------------------------

Deno.test("stepIndex never highlights anything in an empty list", () => {
  assertEquals(stepIndex(-1, 1, 0), -1)
  assertEquals(stepIndex(-1, -1, 0), -1)
  assertEquals(stepIndex(0, -1, 0), -1)
  assertEquals(stepIndex(3, 1, 0), -1)
})

Deno.test("stepIndex clamps within non-empty lists and recovers stale indexes", () => {
  assertEquals(stepIndex(-1, 1, 3), 0)
  assertEquals(stepIndex(-1, -1, 3), 2)
  assertEquals(stepIndex(0, -1, 3), 0)
  assertEquals(stepIndex(2, 1, 3), 2)
  assertEquals(stepIndex(1, 1, 3), 2)
  assertEquals(stepIndex(7, 1, 3), 0)
})

Deno.test("optionAt only returns real options", () => {
  assertEquals(optionAt([], 0), null)
  assertEquals(optionAt(["a"], -1), null)
  assertEquals(optionAt(["a"], 1), null)
  assertEquals(optionAt(["a", "b"], 1), "b")
})

// --- search controller -------------------------------------------------------

function withSearchEnv(pageUrl, fn) {
  const originals = [globalThis.window, globalThis.document, globalThis.setTimeout, globalThis.clearTimeout]
  const timers = new Map()
  let nextId = 1
  const frame = { loads: [], set src(value) { this.loads.push(value) } }
  globalThis.window = { location: new URL(pageUrl) }
  globalThis.document = { getElementById: (id) => (id === "results_list" ? frame : null) }
  globalThis.setTimeout = (cb) => { const id = nextId++; timers.set(id, cb); return id }
  globalThis.clearTimeout = (id) => { timers.delete(id) }
  const flush = () => { const pending = [...timers.values()]; timers.clear(); pending.forEach(cb => cb()) }
  try {
    fn({ frame, timers, flush })
  } finally {
    [globalThis.window, globalThis.document, globalThis.setTimeout, globalThis.clearTimeout] = originals
  }
}

function buildSearch(initialValue = "") {
  const controller = new SearchController()
  controller.urlValue = "/stories"
  controller.frameIdValue = "results_list"
  controller.debounceValue = 300
  controller.inputTarget = { value: initialValue, focus() {} }
  controller.hasClearButtonTarget = true
  controller.clearButtonTarget = { classList: { toggle() {} } }
  controller.connect()
  return controller
}

Deno.test("clear cancels a pending debounced search and refreshes once", () => {
  withSearchEnv("http://localhost/stories", ({ frame, timers, flush }) => {
    const search = buildSearch()
    search.inputTarget.value = "dragons"
    search.search()
    flush()
    assertEquals(frame.loads, ["http://localhost/stories?query=dragons"])

    search.inputTarget.value = "dragonsx"
    search.search()
    search.clear()
    assertEquals(timers.size, 0)
    flush()
    assertEquals(frame.loads, ["http://localhost/stories?query=dragons", "http://localhost/stories"])
  })
})

Deno.test("clear before any search was applied does not reload the unfiltered list", () => {
  withSearchEnv("http://localhost/stories", ({ frame, flush }) => {
    const search = buildSearch()
    search.inputTarget.value = "ab"
    search.search()
    search.clear()
    flush()
    assertEquals(frame.loads, [])
  })
})

Deno.test("clearing twice only refreshes once", () => {
  withSearchEnv("http://localhost/stories?query=elves", ({ frame, flush }) => {
    const search = buildSearch("elves")
    search.clear()
    search.clear()
    flush()
    assertEquals(frame.loads, ["http://localhost/stories"])
  })
})

Deno.test("disconnect cancels pending searches", () => {
  withSearchEnv("http://localhost/stories", ({ frame, flush }) => {
    const search = buildSearch()
    search.inputTarget.value = "orcs"
    search.search()
    search.disconnect()
    flush()
    assertEquals(frame.loads, [])
  })
})

// --- multi-select controller -------------------------------------------------

function withDomStubs(fn) {
  const original = globalThis.document
  globalThis.document = {
    createElement: () => {
      let text = ""
      return {
        set textContent(value) { text = String(value) },
        get innerHTML() { return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;") }
      }
    },
    addEventListener() {},
    removeEventListener() {}
  }
  try {
    fn()
  } finally {
    globalThis.document = original
  }
}

function classList(initial = []) {
  const set = new Set(initial)
  return {
    add: (c) => set.add(c),
    remove: (c) => set.delete(c),
    contains: (c) => set.has(c),
    toggle: (c, force) => (force ?? !set.has(c)) ? set.add(c) : set.delete(c)
  }
}

function buildMultiSelect(options) {
  const controller = new MultiSelectController()
  const rendered = []
  const selected = []
  controller.optionsValue = options
  controller.fieldNameValue = "story[genre_ids][]"
  controller.hasEmptyMessageValue = false
  controller.pillsTarget = { querySelectorAll: () => [], appendChild() {} }
  controller.inputTarget = { value: "", focus() {}, blur() {} }
  controller.dropdownTarget = { classList: classList(["hidden"]) }
  controller.element = { setAttribute() {}, contains: () => true }
  controller.optionsTarget = {
    set innerHTML(html) {
      rendered.length = 0
      for (const match of html.matchAll(/data-id="(\d+)"\s+data-name="([^"]*)"/g)) {
        rendered.push({
          dataset: { id: match[1], name: match[2] },
          classList: classList(),
          scrollIntoView() {}
        })
      }
    },
    querySelectorAll: () => rendered
  }
  controller.addPill = (id, name) => selected.push({ id, name })
  controller.connect()
  return { controller, rendered, selected }
}

const key = (name) => ({ key: name, preventDefault() {}, target: { value: "" } })

Deno.test("keyboard navigation on empty results never selects a phantom option", () => {
  withDomStubs(() => {
    const { controller, selected } = buildMultiSelect([{ id: 1, name: "Fantasy" }, { id: 2, name: "Horror" }])
    controller.onFocus()
    controller.onInput({ target: { value: "zzz" } })
    assertEquals(controller.highlightedIndex, -1)

    for (const name of ["ArrowUp", "ArrowDown", "ArrowUp", "Enter"]) {
      controller.onKeydown(key(name))
      assertEquals(controller.highlightedIndex, -1)
    }
    assertEquals(selected, [])
  })
})

Deno.test("keyboard navigation recovers when results reappear", () => {
  withDomStubs(() => {
    const { controller, selected } = buildMultiSelect([{ id: 1, name: "Fantasy" }, { id: 2, name: "Horror" }])
    controller.onFocus()
    controller.onInput({ target: { value: "zzz" } })
    controller.onKeydown(key("ArrowUp"))
    controller.onInput({ target: { value: "hor" } })
    assertEquals(controller.highlightedIndex, 0)
    controller.onKeydown(key("Enter"))
    assertEquals(selected, [{ id: 2, name: "Horror" }])
  })
})

Deno.test("Enter does not select while the dropdown is hidden", () => {
  withDomStubs(() => {
    const { controller, selected } = buildMultiSelect([{ id: 1, name: "Fantasy" }])
    controller.onFocus()
    controller.onKeydown(key("Escape"))
    controller.onKeydown(key("ArrowDown"))
    assertEquals(controller.dropdownTarget.classList.contains("hidden"), false)
    assertEquals(controller.highlightedIndex, 0)
    controller.onKeydown(key("Escape"))
    controller.onKeydown(key("Enter"))
    assertEquals(selected, [])
  })
})

Deno.test("selecting every option leaves an empty list that is safe to navigate", () => {
  withDomStubs(() => {
    const { controller, selected } = buildMultiSelect([{ id: 1, name: "Fantasy" }])
    controller.onFocus()
    controller.onKeydown(key("Enter"))
    assertEquals(selected, [{ id: 1, name: "Fantasy" }])
    controller.onKeydown(key("ArrowDown"))
    controller.onKeydown(key("Enter"))
    assertEquals(controller.highlightedIndex, -1)
    assertEquals(selected.length, 1)
  })
})
