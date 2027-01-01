import { assert, assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base so its draft lifecycle can
// be exercised without a browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/story_editor_controller.js", import.meta.url))
const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
const { default: StoryEditorController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

const STORY_ID = 7
const KEY = `blanksies-draft-story-${STORY_ID}`
const SERVER_UPDATED_AT = "2030-01-01T00:00:00Z"

function withBrowserStubs(fn) {
  const originalDocument = globalThis.document
  const originalStorage = Object.getOwnPropertyDescriptor(globalThis, "localStorage")
  const listeners = new Map()
  const store = new Map()
  globalThis.document = {
    addEventListener(name, handler) { listeners.set(name, handler) },
    removeEventListener(name, handler) { if (listeners.get(name) === handler) listeners.delete(name) }
  }
  // Deno ships a persistent localStorage; replace it with an in-memory stub.
  Object.defineProperty(globalThis, "localStorage", {
    configurable: true,
    value: {
      getItem: (key) => store.has(key) ? store.get(key) : null,
      setItem: (key, value) => store.set(key, String(value)),
      removeItem: (key) => store.delete(key)
    }
  })
  const dispatch = (name, target, detail) => listeners.get(name)?.({ target, detail })
  try {
    fn({ dispatch, store })
  } finally {
    globalThis.document = originalDocument
    if (originalStorage) Object.defineProperty(globalThis, "localStorage", originalStorage)
    else delete globalThis.localStorage
  }
}

function buildController({ title = "Server title", text = "Server text", originalText = "Server original" } = {}) {
  const storyForm = { id: "story" }
  const controller = new StoryEditorController()
  controller.storyIdValue = STORY_ID
  controller.updatedAtValue = SERVER_UPDATED_AT
  controller.hasStatusTarget = false
  controller.hasTitleTarget = true
  controller.titleTarget = { value: title, form: storyForm }
  controller.hasTextTarget = true
  controller.textTarget = { value: text, form: storyForm }
  controller.hasOriginalTextTarget = true
  controller.originalTextTarget = { value: originalText, form: storyForm }
  return { controller, storyForm }
}

function edit(controller, field, value) {
  controller[`${field}Target`].value = value
  controller.saveDraft()
}

const storedDraft = (store) => store.has(KEY) ? JSON.parse(store.get(KEY)) : null

Deno.test("blank and prompt form submissions keep the story draft", () => {
  withBrowserStubs(({ dispatch, store }) => {
    const { controller } = buildController()
    controller.connect()
    edit(controller, "text", "Unsaved story text")

    for (const otherForm of [{ id: "blank" }, { id: "prompt" }]) {
      const submission = {}
      dispatch("turbo:submit-start", otherForm, { formSubmission: submission })
      dispatch("turbo:submit-end", otherForm, { formSubmission: submission, success: true })
    }

    assertEquals(storedDraft(store)?.text, "Unsaved story text")
  })
})

Deno.test("a failed story save keeps the draft", () => {
  withBrowserStubs(({ dispatch, store }) => {
    const { controller, storyForm } = buildController()
    controller.connect()
    edit(controller, "title", "")

    const submission = {}
    dispatch("turbo:submit-start", storyForm, { formSubmission: submission })
    assertEquals(storedDraft(store)?.title, "", "starting a save must not clear the draft")
    dispatch("turbo:submit-end", storyForm, { formSubmission: submission, success: false })

    assertEquals(storedDraft(store)?.title, "")
  })
})

Deno.test("a successful story save clears its matching draft revision", () => {
  withBrowserStubs(({ dispatch, store }) => {
    const { controller, storyForm } = buildController()
    controller.connect()
    edit(controller, "text", "Saved text")

    const submission = {}
    dispatch("turbo:submit-start", storyForm, { formSubmission: submission })
    dispatch("turbo:submit-end", storyForm, { formSubmission: submission, success: true })

    assertEquals(storedDraft(store), null)
  })
})

Deno.test("a successful save keeps edits made while it was in flight", () => {
  withBrowserStubs(({ dispatch, store }) => {
    const { controller, storyForm } = buildController()
    controller.connect()
    edit(controller, "text", "Submitted text")

    const submission = {}
    dispatch("turbo:submit-start", storyForm, { formSubmission: submission })
    edit(controller, "text", "Typed during save")
    dispatch("turbo:submit-end", storyForm, { formSubmission: submission, success: true })

    assertEquals(storedDraft(store)?.text, "Typed during save")

    // The success response re-renders the form with server values; the newer
    // edits return when the replacement fields connect.
    const newForm = { id: "story-rerendered" }
    controller.titleTarget = { value: "Server title", form: newForm }
    controller.textTarget = { value: "Submitted text", form: newForm }
    controller.originalTextTarget = { value: "Server original", form: newForm }
    controller.titleTargetConnected()

    assertEquals(controller.textTarget.value, "Typed during save")
  })
})

Deno.test("restores cleared fields from a draft on reconnect", () => {
  withBrowserStubs(({ store }) => {
    const first = buildController()
    first.controller.connect()
    edit(first.controller, "title", "")
    edit(first.controller, "originalText", "")
    first.controller.disconnect()

    const { controller } = buildController()
    controller.connect()

    assertEquals(controller.titleTarget.value, "")
    assertEquals(controller.originalTextTarget.value, "")
    assertEquals(controller.textTarget.value, "Server text")
    assert(store.has(KEY))
  })
})

Deno.test("discards a legacy draft older than the server revision", () => {
  withBrowserStubs(({ store }) => {
    store.set(KEY, JSON.stringify({ title: "Stale", text: "Stale", originalText: "Stale", savedAt: "2020-01-01T00:00:00Z" }))
    const { controller } = buildController()
    controller.connect()

    assertEquals(controller.titleTarget.value, "Server title")
    assertEquals(store.has(KEY), false)
  })
})
