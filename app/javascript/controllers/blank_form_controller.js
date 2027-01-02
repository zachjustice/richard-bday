import { Controller } from "@hotwired/stimulus"
import { PromptSelection, PromptSearch, parseTags, matchPrompts } from "lib/prompt_selection"

const EXISTING_PROMPT_FIELD = "blank[existing_prompt_ids][]"

export default class extends Controller {
  static targets = [
    "tagsInput",
    "promptsList",
    "promptCount",
    "newPromptsList",
    "newPromptField",
    "newPromptInput",
    "submitButton",
    "validationHint",
    "hiddenSelections",
    "hiddenSelectionsNotice"
  ]

  static values = {
    storyId: Number,
    blankId: Number,
    editMode: Boolean,
    existingPromptIds: Array
  }

  connect() {
    this.promptsCache = null
    this.promptsRequest = null
    this.filterDebounceTimer = null
    this.hasAttemptedSubmit = false
    this.search = new PromptSearch()
    // existingPromptIds holds the saved prompts, or the ids submitted on a
    // failed save, so a retry starts with the same choices.
    this.selection = new PromptSelection(this.existingPromptIdsValue || [])
    this.syncHiddenSelections()

    if (this.tagsInputTarget.value.trim().length > 0) {
      this.runFilter()
    }
  }

  disconnect() {
    clearTimeout(this.filterDebounceTimer)
    this.search.cancel()
  }

  submitForm(event) {
    this.hasAttemptedSubmit = true
    this.syncHiddenSelections()
    if (!this.validateSelection()) {
      event.preventDefault()
    }
  }

  filterPrompts() {
    clearTimeout(this.filterDebounceTimer)
    // Anything still in flight belongs to older tags.
    this.search.cancel()
    this.filterDebounceTimer = setTimeout(() => this.runFilter(), 300)
  }

  runFilter() {
    const tags = parseTags(this.tagsInputTarget.value)
    if (tags.length === 0) {
      this.search.cancel()
      this.showEmptyPromptsMessage()
      return
    }
    return this.fetchAndFilterPrompts(tags)
  }

  async fetchAndFilterPrompts(tags) {
    const token = this.search.begin()
    try {
      const prompts = await this.loadPrompts()
      if (!this.search.isCurrent(token)) return

      const matchingPrompts = matchPrompts(prompts, tags)
      this.renderPromptsList(matchingPrompts)
      this.updatePromptCount(matchingPrompts.length)
    } catch (error) {
      if (!this.search.isCurrent(token)) return
      console.error("Failed to fetch prompts:", error)
      this.showErrorMessage()
    }
  }

  // Share one request between overlapping searches; a failed request is not
  // cached so the next search retries it.
  loadPrompts() {
    if (this.promptsCache) return Promise.resolve(this.promptsCache)
    if (!this.promptsRequest) {
      this.promptsRequest = fetch(`/stories/${this.storyIdValue}/prompts`, {
        headers: { Accept: "application/json" }
      })
        .then(response => {
          if (!response.ok) throw new Error(`Prompt request failed with status ${response.status}`)
          return response.json()
        })
        .then(prompts => {
          this.promptsCache = prompts
          return prompts
        })
        .finally(() => {
          this.promptsRequest = null
        })
    }
    return this.promptsRequest
  }

  renderPromptsList(prompts) {
    if (prompts.length === 0) {
      this.promptsListTarget.innerHTML =
        '<p class="text-secondary">No matching prompts found. Create new ones below!</p>'
    } else {
      this.promptsListTarget.innerHTML = prompts.map(prompt => this.promptCheckboxTemplate(prompt)).join("")
    }
    this.syncHiddenSelections()
    this.validateSelection()
  }

  togglePrompt(event) {
    this.selection.set(event.target.value, event.target.checked)
    this.syncHiddenSelections()
    this.validateSelection()
  }

  visiblePromptCheckboxes() {
    return Array.from(this.promptsListTarget.querySelectorAll(`input[type="checkbox"][name="${EXISTING_PROMPT_FIELD}"]`))
  }

  // Selections hidden by the current filter are submitted through hidden
  // inputs; visible ones through their checkboxes, so nothing is sent twice.
  syncHiddenSelections() {
    if (!this.hasHiddenSelectionsTarget) return

    const visibleIds = this.visiblePromptCheckboxes().map(checkbox => {
      checkbox.checked = this.selection.has(checkbox.value)
      return checkbox.value
    })
    const hiddenIds = this.selection.hiddenIds(visibleIds)

    this.hiddenSelectionsTarget.replaceChildren(...hiddenIds.map(id => {
      const input = document.createElement("input")
      input.type = "hidden"
      input.name = EXISTING_PROMPT_FIELD
      input.value = id
      return input
    }))

    if (this.hasHiddenSelectionsNoticeTarget) {
      const count = hiddenIds.length
      this.hiddenSelectionsNoticeTarget.hidden = count === 0
      this.hiddenSelectionsNoticeTarget.textContent = count === 0 ? "" :
        `${count} selected ${count === 1 ? "prompt is" : "prompts are"} hidden by the current tags and will still be saved.`
    }
  }

  promptCheckboxTemplate(prompt) {
    const tags = prompt.tags.split(",").map(t =>
      `<span class="tag">${this.escapeHtml(t.trim())}</span>`
    ).join("")

    const usageText = prompt.usage_count ? ` (Used in ${prompt.usage_count} ${prompt.usage_count === 1 ? "story" : "stories"})` : ""
    const checked = this.selection.has(prompt.id) ? " checked" : ""

    return `
      <label class="prompt-checkbox">
        <input type="checkbox"
               name="${EXISTING_PROMPT_FIELD}"
               value="${this.escapeHtml(String(prompt.id))}"
               class="form-checkbox"${checked}
               data-action="change->blank-form#togglePrompt">
        <span class="prompt-checkbox-label">
          ${this.escapeHtml(prompt.description)}${usageText}
          <span class="prompt-checkbox-tags">${tags}</span>
        </span>
      </label>
    `
  }

  escapeHtml(text) {
    const div = document.createElement('div')
    div.textContent = text
    return div.innerHTML
  }

  updatePromptCount(count) {
    this.promptCountTarget.textContent = `(${count} matching)`
  }

  showEmptyPromptsMessage() {
    this.promptsListTarget.innerHTML =
      '<p class="text-secondary">Enter tags above to see matching prompts</p>'
    this.updatePromptCount(0)
    this.syncHiddenSelections()
  }

  addNewPromptField(event) {
    event.preventDefault()

    const template = document.createElement('div')
    template.className = 'new-prompt-field'
    template.dataset.blankFormTarget = 'newPromptField'
    template.innerHTML = `
      <textarea name="blank[new_prompts][][description]"
                class="story-form-textarea"
                rows="2"
                placeholder="What is a funny animal?"
                data-blank-form-target="newPromptInput"
                data-action="input->blank-form#validateSelection"></textarea>
      <button type="button"
              class="btn-icon remove-prompt"
              data-action="click->blank-form#removeNewPromptField">
        🗑️
      </button>
    `

    this.newPromptsListTarget.appendChild(template)
    template.querySelector('textarea').focus()
    this.validateSelection()
  }

  removeNewPromptField(event) {
    event.preventDefault()
    const field = event.target.closest('.new-prompt-field')
    field.remove()
    this.validateSelection()
  }

  validateSelection() {
    const hasExistingSelected = this.selection.size > 0
    const hasNewPrompts = Array.from(this.element.querySelectorAll('.story-form-textarea')).some(input => input.value.trim().length > 0)

    const isValid = hasExistingSelected || hasNewPrompts

    if (this.hasAttemptedSubmit) {
      this.validationHintTarget.style.display = isValid ? 'none' : 'block'
    }

    return isValid
  }

  showErrorMessage() {
    this.promptsListTarget.innerHTML =
      '<p class="text-error">Failed to load prompts. Edit the tags to try again.</p>'
    this.syncHiddenSelections()
  }
}
