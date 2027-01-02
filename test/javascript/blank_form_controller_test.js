import { assertEquals } from "https://deno.land/std/assert/mod.ts"

const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/blank_form_controller.js", import.meta.url))
const controllerSource = source
  .replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  .replace('from "lib/prompt_selection"', `from "${new URL("../../app/javascript/lib/prompt_selection.js", import.meta.url)}"`)
const { default: BlankFormController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

const PROMPTS = [
  { id: 1, description: "Name an animal", tags: "animal,noun" },
  { id: 2, description: "Give me an adjective", tags: "adjective" },
  { id: 3, description: "Name a place", tags: "place,noun" }
]

function deferred() {
  let resolve, reject
  const promise = new Promise((res, rej) => { resolve = res; reject = rej })
  return { promise, resolve, reject }
}

// A prompts list whose "DOM" is the checkboxes of the last rendered prompts.
function buildController({ tags = "", existing = [] } = {}) {
  const controller = new BlankFormController()
  const rendered = []
  const list = {
    checkboxes: [],
    set innerHTML(html) {
      this.checkboxes = Array.from(html.matchAll(/value="([^"]+)"(?:\s*class="form-checkbox"(\s*checked)?)?/g))
        .map(match => ({ value: match[1], checked: Boolean(match[2]) }))
    },
    querySelectorAll() { return this.checkboxes }
  }
  const hidden = { inputs: [], replaceChildren(...inputs) { this.inputs = inputs } }
  const notice = { hidden: true, textContent: "" }

  controller.element = { querySelectorAll: () => [] }
  controller.storyIdValue = 1
  controller.existingPromptIdsValue = existing
  controller.tagsInputTarget = { value: tags }
  controller.promptsListTarget = list
  controller.promptCountTarget = { textContent: "" }
  controller.hasHiddenSelectionsTarget = true
  controller.hiddenSelectionsTarget = hidden
  controller.hasHiddenSelectionsNoticeTarget = true
  controller.hiddenSelectionsNoticeTarget = notice
  controller.validationHintTarget = { style: {} }

  const originalRender = controller.renderPromptsList.bind(controller)
  controller.renderPromptsList = (prompts) => {
    rendered.push(prompts.map(p => p.id))
    originalRender(prompts)
  }

  // Everything the form would submit for blank[existing_prompt_ids][].
  const submittedIds = () => [
    ...list.checkboxes.filter(c => c.checked).map(c => c.value),
    ...hidden.inputs.map(i => i.value)
  ].sort()

  return { controller, rendered, list, hidden, notice, submittedIds }
}

async function withStubs(fn) {
  const originals = [globalThis.fetch, globalThis.document, globalThis.setTimeout, globalThis.clearTimeout]
  const requests = []
  globalThis.fetch = (url) => {
    const request = deferred()
    requests.push({ url, ...request })
    return request.promise
  }
  globalThis.document = {
    createElement: () => {
      const el = { innerHTML: "" }
      Object.defineProperty(el, "textContent", { set(v) { el.innerHTML = String(v).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;") } })
      return el
    }
  }
  globalThis.setTimeout = () => 0
  globalThis.clearTimeout = () => {}
  try {
    await fn(requests)
  } finally {
    [globalThis.fetch, globalThis.document, globalThis.setTimeout, globalThis.clearTimeout] = originals
  }
}

const respond = (request, body, ok = true) =>
  request.resolve({ ok, status: ok ? 200 : 500, json: () => Promise.resolve(body) })
const flush = () => new Promise(resolve => queueMicrotask(resolve)).then(() => new Promise(r => Promise.resolve().then(r)))
async function settle() { for (let i = 0; i < 10; i++) await flush() }

Deno.test("a slow search for old tags cannot replace the current results", async () => {
  await withStubs(async (requests) => {
    const { controller, rendered } = buildController()
    controller.connect()

    controller.tagsInputTarget.value = "adjective"
    const older = controller.runFilter()
    controller.tagsInputTarget.value = "place"
    const newer = controller.runFilter()

    assertEquals(requests.length, 1, "overlapping searches share one request")
    respond(requests[0], PROMPTS)
    await Promise.all([older, newer])

    assertEquals(rendered, [[3]])
    assertEquals(controller.promptCountTarget.textContent, "(1 matching)")
  })
})

Deno.test("typing again cancels a search that is still loading", async () => {
  await withStubs(async (requests) => {
    const { controller, rendered } = buildController()
    controller.connect()

    controller.tagsInputTarget.value = "adjective"
    const pending = controller.runFilter()
    controller.filterPrompts() // new keystroke, debounce not yet fired
    respond(requests[0], PROMPTS)
    await pending

    assertEquals(rendered, [])
  })
})

Deno.test("a failed load is retried by the next search", async () => {
  await withStubs(async (requests) => {
    const { controller, rendered } = buildController({ tags: "noun" })
    const originalError = console.error
    console.error = () => {}
    try {
      controller.connect()
      respond(requests[0], null, false)
      await settle()
    } finally {
      console.error = originalError
    }
    assertEquals(rendered, [])

    const retry = controller.runFilter()
    assertEquals(requests.length, 2)
    respond(requests[1], PROMPTS)
    await retry
    assertEquals(rendered, [[1, 3]])
  })
})

Deno.test("selections hidden by the filter are still submitted", async () => {
  await withStubs(async (requests) => {
    const { controller, notice, submittedIds } = buildController({ tags: "animal", existing: ["1"] })
    controller.connect()
    assertEquals(submittedIds(), ["1"], "saved prompts are submitted before the search finishes")

    respond(requests[0], PROMPTS)
    await settle()
    assertEquals(submittedIds(), ["1"])

    // Choose another prompt, then filter both out of view.
    controller.tagsInputTarget.value = "place"
    await controller.runFilter()
    controller.togglePrompt({ target: { value: "3", checked: true } })
    controller.tagsInputTarget.value = "adjective"
    await controller.runFilter()

    assertEquals(submittedIds(), ["1", "3"])
    assertEquals(notice.hidden, false)
    assertEquals(controller.validateSelection(), true)

    // Bringing a prompt back shows it checked, without a duplicate hidden input.
    controller.tagsInputTarget.value = "noun"
    await controller.runFilter()
    assertEquals(submittedIds(), ["1", "3"])
    assertEquals(notice.hidden, true)

    // Unchecking removes it from the submission.
    controller.togglePrompt({ target: { value: "1", checked: false } })
    assertEquals(submittedIds(), ["3"])
  })
})

Deno.test("clearing tags keeps selections", async () => {
  await withStubs(async () => {
    const { controller, submittedIds } = buildController({ existing: ["2"] })
    controller.connect()
    controller.tagsInputTarget.value = " "
    controller.runFilter()
    assertEquals(submittedIds(), ["2"])
    assertEquals(controller.validateSelection(), true)
  })
})
