import { assert, assertEquals } from "https://deno.land/std/assert/mod.ts"

// Load the controller with a minimal Stimulus base and a tiny fake DOM so the
// selection/summary logic can be exercised without a browser.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/story_selection_controller.js", import.meta.url))
const controllerSource = source.replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
const { default: StorySelectionController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

function classList(initial = []) {
  const set = new Set(initial)
  return {
    add: (c) => set.add(c),
    remove: (c) => set.delete(c),
    contains: (c) => set.has(c),
    toggle: (c, force) => { (force ?? !set.has(c)) ? set.add(c) : set.delete(c) }
  }
}

function fakeNode(extra = {}) {
  return {
    classList: classList(extra.classes),
    style: {},
    dataset: extra.dataset || {},
    textContent: "",
    offsetHeight: 0,
    addEventListener() {},
    removeEventListener() {},
    focus() { this.focused = true },
    ...extra.props
  }
}

function radio(name, value, label, checked = false) {
  const group = []
  const input = {
    name, value, checked, label,
    closest: (sel) => (sel === "label" ? label : null),
    matches: (sel) => sel === `input[name="${name}"]`,
    group
  }
  label.querySelector = (sel) => (sel === `input[name="${name}"]` ? input : null)
  label.closest = (sel) => (sel === "label" ? label : null)
  return input
}

function cardFor(label) {
  return { closest: (sel) => (sel === "label" ? label : null), matches: () => false }
}

function build({ votingStyle = "vote_once" } = {}) {
  const storyLabels = [
    fakeNode({ dataset: { storyTitle: "Dragon Tale", storyAuthor: "ana", storyGenres: "fantasy" } }),
    fakeNode({ dataset: { storyTitle: "Space Heist", storyAuthor: "", storyGenres: "scifi" } })
  ]
  const stories = storyLabels.map((l, i) => radio("story", String(i + 1), l))
  const styleLabels = [
    fakeNode({ dataset: { votingStyleName: "Vote Once" } }),
    fakeNode({ dataset: { votingStyleName: "Ranked Top 3" } })
  ]
  const styles = [
    radio("room[voting_style]", "vote_once", styleLabels[0], votingStyle === "vote_once"),
    radio("room[voting_style]", "ranked_top_3", styleLabels[1], votingStyle === "ranked_top_3")
  ]

  const submitListeners = []
  const form = {
    addEventListener: (n, h) => n === "submit" && submitListeners.push(h),
    removeEventListener: (n, h) => {
      const i = submitListeners.indexOf(h)
      if (i >= 0) submitListeners.splice(i, 1)
    }
  }

  const element = {
    offsetHeight: 0,
    querySelector(sel) {
      if (sel === "form") return form
      if (sel === 'input[name="story"]:checked') return stories.find(s => s.checked) || null
      if (sel === 'input[name="room[voting_style]"]:checked') return styles.find(s => s.checked) || null
      return null
    }
  }

  const c = new StorySelectionController()
  c.element = element
  c.storyItemTargets = storyLabels
  c.storySectionTarget = fakeNode({ classes: ["accordion-section-expanded"] })
  c.storySectionContentTarget = fakeNode()
  c.storySectionSummaryTarget = fakeNode({ classes: ["hidden"] })
  c.storyChevronTarget = fakeNode({ classes: ["accordion-chevron-expanded"] })
  c.votingSectionTarget = fakeNode()
  c.votingSectionContentTarget = fakeNode({ classes: ["accordion-content-collapsed"] })
  c.votingSectionSummaryTarget = fakeNode({ classes: ["hidden"] })
  c.votingChevronTarget = fakeNode()
  c.selectedStoryNameTarget = fakeNode()
  c.selectedVotingStyleTarget = fakeNode()
  c.noResultsTarget = fakeNode({ classes: ["hidden"] })
  c.searchInputTarget = fakeNode({ props: { value: "" } })

  // Simulates a user click on a card: the card's click fires first, then the
  // browser activates the radio, which fires change only if it wasn't checked.
  const clickCard = (input, handler) => {
    c[handler]({ type: "click", target: cardFor(input.label) })
    if (!input.checked) {
      stories.concat(styles).filter(r => r.name === input.name).forEach(r => { r.checked = false })
      input.checked = true
      c[handler]({ type: "change", target: input })
    }
  }

  const submit = () => {
    const event = { defaultPrevented: false, preventDefault() { this.defaultPrevented = true }, stopImmediatePropagation() {} }
    submitListeners.forEach(h => h(event))
    return event
  }

  return { c, stories, styles, clickCard, submit, submitListeners }
}

function withBrowserStubs(fn) {
  const original = globalThis.window
  globalThis.window = { matchMedia: () => ({ matches: true }) }
  try {
    fn()
  } finally {
    globalThis.window = original
  }
}

Deno.test("initial summaries reflect the server-selected voting style and no story", () => {
  withBrowserStubs(() => {
    const { c } = build({ votingStyle: "ranked_top_3" })
    c.connect()
    assertEquals(c.selectedVotingStyleTarget.textContent, "Ranked Top 3")
    assertEquals(c.selectedStoryNameTarget.textContent, "None")
    c.disconnect()
  })
})

Deno.test("filtering out the selected story deselects it and updates the summary", () => {
  withBrowserStubs(() => {
    const { c, stories, clickCard } = build()
    c.connect()
    clickCard(stories[0], "selectStory")
    assertEquals(c.selectedStoryNameTarget.textContent, "Dragon Tale by ana")

    c.performFilter("space")
    assertEquals(stories[0].checked, false)
    assert(c.storyItemTargets[0].classList.contains("hidden"))
    assertEquals(c.selectedStoryNameTarget.textContent, "None")

    // Clearing the filter does not silently reselect it.
    c.performFilter("")
    assertEquals(stories[0].checked, false)
    assertEquals(c.selectedStoryNameTarget.textContent, "None")
    c.disconnect()
  })
})

Deno.test("a submit during a pending filter cannot start a now-hidden story", () => {
  withBrowserStubs(() => {
    const { c, stories, clickCard, submit } = build()
    c.connect()
    clickCard(stories[0], "selectStory")
    c.toggleStorySection() // reopen to search

    c.searchInputTarget.value = "space"
    c.filterStories({ target: c.searchInputTarget })
    const event = submit()

    assert(event.defaultPrevented, "submit must be blocked")
    assertEquals(stories[0].checked, false)
    assertEquals(c.storySectionExpanded, true)
    assertEquals(c.selectedStoryNameTarget.textContent, "None")
    c.disconnect()
  })
})

Deno.test("a visible selected story submits normally", () => {
  withBrowserStubs(() => {
    const { c, stories, clickCard, submit } = build()
    c.connect()
    clickCard(stories[1], "selectStory")
    assertEquals(c.selectedStoryNameTarget.textContent, "Space Heist")
    assertEquals(submit().defaultPrevented, false)
    c.disconnect()
  })
})

Deno.test("submitting without a story expands the story section", () => {
  withBrowserStubs(() => {
    const { c, submit } = build()
    c.connect()
    c.toggleVotingSection()
    assertEquals(c.storySectionExpanded, false)
    assert(submit().defaultPrevented)
    assertEquals(c.storySectionExpanded, true)
    assertEquals(c.votingSectionExpanded, false)
    c.disconnect()
  })
})

Deno.test("rapid voting style toggles keep summary and checked radio aligned", () => {
  withBrowserStubs(() => {
    const { c, styles, clickCard } = build()
    c.connect()
    c.toggleVotingSection()
    for (let i = 0; i < 7; i++) {
      const target = styles[i % 2 === 0 ? 1 : 0]
      clickCard(target, "selectVotingStyle")
      const checked = styles.find(s => s.checked)
      assertEquals(c.selectedVotingStyleTarget.textContent, checked.label.dataset.votingStyleName)
    }
    assertEquals(styles[1].checked, true)
    assertEquals(c.selectedVotingStyleTarget.textContent, "Ranked Top 3")
    c.disconnect()
  })
})

Deno.test("clicking the initially selected voting style collapses without changing it", () => {
  withBrowserStubs(() => {
    const { c, styles, clickCard } = build({ votingStyle: "vote_once" })
    c.connect()
    c.toggleVotingSection()
    assertEquals(c.votingSectionExpanded, true)
    clickCard(styles[0], "selectVotingStyle")
    assertEquals(c.votingSectionExpanded, false)
    assertEquals(styles[0].checked, true)
    assertEquals(c.selectedVotingStyleTarget.textContent, "Vote Once")
    assertEquals(c.votingSectionSummaryTarget.classList.contains("hidden"), false)
    c.disconnect()
  })
})

Deno.test("reclicking the selected story collapses; switching stories updates the summary", () => {
  withBrowserStubs(() => {
    const { c, stories, clickCard } = build()
    c.connect()
    clickCard(stories[0], "selectStory")
    assertEquals(c.storySectionExpanded, false)
    assertEquals(c.votingSectionExpanded, true)
    c.toggleStorySection()
    clickCard(stories[1], "selectStory")
    assertEquals(c.selectedStoryNameTarget.textContent, "Space Heist")
    c.toggleStorySection()
    clickCard(stories[1], "selectStory")
    assertEquals(c.storySectionExpanded, false)
    assertEquals(c.selectedStoryNameTarget.textContent, "Space Heist")
    c.disconnect()
  })
})

Deno.test("disconnect removes the submit listener and pending filter", () => {
  withBrowserStubs(() => {
    const { c, submitListeners } = build()
    c.connect()
    assertEquals(submitListeners.length, 1)
    c.filterStories({ target: { value: "x" } })
    c.disconnect()
    assertEquals(submitListeners.length, 0)
    assertEquals(c.filterTimeout, null)
  })
})
