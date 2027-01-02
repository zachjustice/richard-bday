import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [
    "searchInput",
    "storySection",
    "storySectionContent",
    "storySectionSummary",
    "storyItem",
    "votingSection",
    "votingSectionContent",
    "votingSectionSummary",
    "noResults",
    "selectedStoryName",
    "selectedVotingStyle",
    "storyChevron",
    "votingChevron"
  ]

  connect() {
    this.storySectionExpanded = true
    this.votingSectionExpanded = false
    this.filterTimeout = null
    this._transitionHandlers = new Map()
    this._form = this.element.querySelector('form')
    this._onSubmit = this.handleSubmit.bind(this)
    this._form?.addEventListener('submit', this._onSubmit)
    this.syncSummaries()
  }

  disconnect() {
    clearTimeout(this.filterTimeout)
    this.filterTimeout = null
    this._form?.removeEventListener('submit', this._onSubmit)
    this._transitionHandlers.forEach((handler, el) => el.removeEventListener('transitionend', handler))
    this._transitionHandlers.clear()
  }

  // Summaries are always derived from the checked inputs so they can never drift from
  // the value that will actually be submitted (initial render, form restoration, rapid
  // clicks and filtering all go through here).
  syncSummaries() {
    const story = this._checkedStory()
    if (story) {
      const label = story.closest('label')
      const title = label?.dataset.storyTitle || ''
      const author = label?.dataset.storyAuthor || ''
      this.selectedStoryNameTarget.textContent = author ? `${title} by ${author}` : title
    } else {
      this.selectedStoryNameTarget.textContent = 'None'
    }

    const style = this._checkedVotingStyle()
    this.selectedVotingStyleTarget.textContent = style?.closest('label')?.dataset.votingStyleName || ''
  }

  filterStories(event) {
    clearTimeout(this.filterTimeout)
    const value = event.target.value
    this.filterTimeout = setTimeout(() => {
      this.filterTimeout = null
      this.performFilter(value)
    }, 150)
  }

  flushFilter() {
    if (this.filterTimeout === null) return
    clearTimeout(this.filterTimeout)
    this.filterTimeout = null
    this.performFilter(this.searchInputTarget.value)
  }

  performFilter(value) {
    const query = (value || '').toLowerCase().trim()

    let visibleCount = 0
    this.storyItemTargets.forEach(item => {
      const title = (item.dataset.storyTitle || '').toLowerCase()
      const author = (item.dataset.storyAuthor || '').toLowerCase()
      const genres = (item.dataset.storyGenres || '').toLowerCase()

      const matches = !query ||
        title.includes(query) ||
        author.includes(query) ||
        genres.includes(query)

      item.classList.toggle('hidden', !matches)
      if (matches) {
        visibleCount++
      } else {
        // A story the host can no longer see must not stay selected, otherwise
        // Start Game would launch a story that isn't on screen.
        const input = item.querySelector('input[name="story"]')
        if (input?.checked) input.checked = false
      }
    })

    this.noResultsTarget.classList.toggle('hidden', visibleCount > 0)
    this.syncSummaries()
  }

  handleSubmit(event) {
    this.flushFilter()
    const story = this._checkedStory()
    if (story && !story.closest('label')?.classList.contains('hidden')) return

    if (story) story.checked = false
    this.syncSummaries()
    event.preventDefault()
    event.stopImmediatePropagation?.()
    this._setState({ story: true, voting: false })
    this.searchInputTarget.focus?.()
  }

  // Bound to both the radio's change event and a click on its card. A click on the
  // card of the already-checked story fires no change, so it collapses the section;
  // any other click is left to the change event that follows label activation.
  selectStory(event) {
    const input = this._radioFor(event, 'story')
    if (!input) return

    if (event.type === 'click') {
      if (input.checked) this._setState({ story: false, voting: this.votingSectionExpanded })
      return
    }

    this.syncSummaries()
    if (input.checked) this._setState({ story: false, voting: true })
  }

  selectVotingStyle(event) {
    const input = this._radioFor(event, 'room[voting_style]')
    if (!input) return

    if (event.type === 'click') {
      if (input.checked) this._setState({ story: this.storySectionExpanded, voting: false })
      return
    }

    this.syncSummaries()
    if (input.checked) this._setState({ story: this.storySectionExpanded, voting: false })
  }

  _radioFor(event, name) {
    const target = event.target
    if (target?.matches?.(`input[name="${name}"]`)) return target
    return target?.closest?.('label')?.querySelector(`input[name="${name}"]`) || null
  }

  _checkedStory() {
    return this.element.querySelector('input[name="story"]:checked')
  }

  _checkedVotingStyle() {
    return this.element.querySelector('input[name="room[voting_style]"]:checked')
  }

  toggleStorySection() {
    if (this.storySectionExpanded) {
      this._setState({ story: false, voting: this.votingSectionExpanded })
    } else {
      this._setState({ story: true, voting: false })
    }
  }

  toggleVotingSection() {
    if (this.votingSectionExpanded) {
      this._setState({ story: this.storySectionExpanded, voting: false })
    } else {
      this._setState({ story: false, voting: true })
    }
  }

  expandStorySection() { this._setState({ story: true, voting: false }) }
  collapseStorySection() { this._setState({ story: false, voting: this.votingSectionExpanded }) }
  expandVotingSection() { this._setState({ story: false, voting: true }) }
  collapseVotingSection() { this._setState({ story: this.storySectionExpanded, voting: false }) }

  _storyParts() {
    return {
      section: this.storySectionTarget,
      content: this.storySectionContentTarget,
      summary: this.storySectionSummaryTarget,
      chevron: this.storyChevronTarget,
    }
  }

  _votingParts() {
    return {
      section: this.votingSectionTarget,
      content: this.votingSectionContentTarget,
      summary: this.votingSectionSummaryTarget,
      chevron: this.votingChevronTarget,
    }
  }

  _setState({ story, voting }) {
    let opening = null
    let closing = null

    if (this.storySectionExpanded !== story) {
      if (story) opening = this._storyParts()
      else closing = this._storyParts()
    }

    if (this.votingSectionExpanded !== voting) {
      if (voting) opening = this._votingParts()
      else closing = this._votingParts()
    }

    this.storySectionExpanded = story
    this.votingSectionExpanded = voting

    if (!opening && !closing) return

    this._animateSwap({ opening, closing })
  }

  // Coordinated open/close. Uses a FLIP-style pass so the opening section's animation
  // target reflects the layout AFTER the closing section has fully collapsed — otherwise
  // a flex-allocated opening would jump from the mid-collapse measurement to its final size
  // when the inline max-height is cleared.
  _animateSwap({ opening, closing }) {
    const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches

    this._cancelTransition(opening?.content)
    this._cancelTransition(closing?.content)

    const closingStart = closing ? closing.content.offsetHeight : 0
    let openingTarget = 0

    if (opening) {
      opening.content.style.transition = 'none'
      if (closing) closing.content.style.transition = 'none'

      // Apply final layout state to measure opening's settled height
      if (closing) {
        closing.section.classList.remove('accordion-section-expanded')
        closing.content.style.maxHeight = '0px'
      }
      opening.section.classList.add('accordion-section-expanded')
      opening.content.classList.remove('accordion-content-collapsed')
      opening.content.style.maxHeight = ''

      void this.element.offsetHeight
      openingTarget = opening.content.offsetHeight

      // Restore initial state so the animation can replay from the visible starting point
      if (closing) {
        closing.section.classList.add('accordion-section-expanded')
        closing.content.style.maxHeight = `${closingStart}px`
      }
      opening.section.classList.remove('accordion-section-expanded')
      opening.content.classList.add('accordion-content-collapsed')
      opening.content.style.maxHeight = ''

      void this.element.offsetHeight

      opening.content.style.transition = ''
      if (closing) closing.content.style.transition = ''
    }

    // Apply the real state change, pinning content heights so the transition starts cleanly
    if (closing) {
      closing.content.style.maxHeight = `${closingStart}px`
      closing.section.classList.remove('accordion-section-expanded')
      closing.summary.classList.remove('hidden')
      closing.chevron.classList.remove('accordion-chevron-expanded')
    }
    if (opening) {
      opening.content.style.maxHeight = '0px'
      opening.section.classList.add('accordion-section-expanded')
      opening.content.classList.remove('accordion-content-collapsed')
      opening.summary.classList.add('hidden')
      opening.chevron.classList.add('accordion-chevron-expanded')
    }

    void this.element.offsetHeight

    if (reducedMotion) {
      if (closing) {
        closing.content.classList.add('accordion-content-collapsed')
        closing.content.style.maxHeight = ''
      }
      if (opening) {
        opening.content.style.maxHeight = ''
      }
      return
    }

    if (closing) {
      closing.content.style.maxHeight = '0px'
      this._onTransitionEnd(closing.content, () => {
        closing.content.classList.add('accordion-content-collapsed')
        closing.content.style.maxHeight = ''
      })
    }
    if (opening) {
      opening.content.style.maxHeight = `${openingTarget}px`
      this._onTransitionEnd(opening.content, () => {
        opening.content.style.maxHeight = ''
      })
    }
  }

  _onTransitionEnd(el, fn) {
    this._cancelTransition(el)
    const handler = (event) => {
      if (event.propertyName !== 'max-height' || event.target !== el) return
      el.removeEventListener('transitionend', handler)
      this._transitionHandlers.delete(el)
      fn()
    }
    this._transitionHandlers.set(el, handler)
    el.addEventListener('transitionend', handler)
  }

  _cancelTransition(el) {
    if (!el) return
    const handler = this._transitionHandlers.get(el)
    if (handler) {
      el.removeEventListener('transitionend', handler)
      this._transitionHandlers.delete(el)
    }
  }
}
