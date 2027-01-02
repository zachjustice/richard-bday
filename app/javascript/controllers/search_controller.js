import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["input", "clearButton"]
  static values = {
    url: String,
    frameId: String,
    debounce: { type: Number, default: 300 }
  }

  connect() {
    this.timeout = null
    // The initially rendered results match the page URL's query, not any
    // value the browser may have restored into the input.
    this.lastQuery = (new URL(window.location.href).searchParams.get("query") || "").trim()
  }

  disconnect() {
    this.cancelPendingSearch()
  }

  search() {
    this.cancelPendingSearch()
    this.toggleClearButton()

    this.timeout = setTimeout(() => {
      this.timeout = null
      this.performSearch()
    }, this.debounceValue)
  }

  clear() {
    // A debounced search queued before the clear must not fire afterwards,
    // otherwise the frame refreshes twice (or reloads the stale query).
    this.cancelPendingSearch()
    this.inputTarget.value = ""
    this.toggleClearButton()
    this.performSearch()
    this.inputTarget.focus()
  }

  cancelPendingSearch() {
    clearTimeout(this.timeout)
    this.timeout = null
  }

  toggleClearButton() {
    if (!this.hasClearButtonTarget) return
    const hasText = this.inputTarget.value.trim().length > 0
    this.clearButtonTarget.classList.toggle("hidden", !hasText)
  }

  performSearch() {
    const query = this.inputTarget.value.trim()
    // Skip refreshes that would reload the results already displayed.
    if (query === this.lastQuery) return
    this.lastQuery = query

    const url = new URL(this.urlValue, window.location.origin)

    if (query) {
      url.searchParams.set("query", query)
    } else {
      url.searchParams.delete("query")
    }

    const frame = document.getElementById(this.frameIdValue)
    if (frame) frame.src = url.toString()
  }
}
