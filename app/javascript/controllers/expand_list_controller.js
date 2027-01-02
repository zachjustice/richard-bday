import { Controller } from "@hotwired/stimulus"

// Shows/hides overflow list items. The collapsed label always reflects the
// current number of hidden items, including after the list changes.
export default class extends Controller {
  static targets = ["overflow", "toggleButton"]

  connect() {
    this.refresh = this.refresh.bind(this)
    if (this.hasOverflowTarget && typeof MutationObserver !== "undefined") {
      this.observer = new MutationObserver(this.refresh)
      this.observer.observe(this.overflowTarget, { childList: true, subtree: true })
    }
    this.refresh()
  }

  disconnect() {
    this.observer?.disconnect()
    this.observer = null
  }

  toggle() {
    if (!this.hasOverflowTarget) return
    this.overflowTarget.classList.toggle("hidden")
    this.refresh()
  }

  get hiddenCount() {
    return this.overflowTarget.querySelectorAll("li").length
  }

  refresh() {
    if (!this.hasOverflowTarget || !this.hasToggleButtonTarget) return
    const expanded = !this.overflowTarget.classList.contains("hidden")
    const label = expanded ? "show less" : `see ${this.hiddenCount} more...`
    if (this.toggleButtonTarget.textContent.trim() !== label) this.toggleButtonTarget.textContent = label
    this.toggleButtonTarget.setAttribute("aria-expanded", String(expanded))
  }
}
