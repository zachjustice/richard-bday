import { Controller } from "@hotwired/stimulus"

// Toggles edge attributes/fade targets based on the scroll position of the
// scrollable element. Besides scroll events, the indicators are refreshed when
// the container or its content resizes and when content is added or removed
// (e.g. Turbo Stream broadcasts or frame loads), so they stay accurate without
// the user having to scroll.
export default class extends Controller {
  static targets = ["scrollable", "leftFade", "rightFade"]

  connect() {
    this.scrollEl = this.hasScrollableTarget ? this.scrollableTarget : this.element
    this.update = this.update.bind(this)
    this.scheduleUpdate = this.scheduleUpdate.bind(this)
    this.handleMutations = this.handleMutations.bind(this)
    this.frame = null

    this.update()
    this.scrollEl.addEventListener("scroll", this.update, { passive: true })
    window.addEventListener("resize", this.scheduleUpdate)

    if (typeof ResizeObserver !== "undefined") {
      this.resizeObserver = new ResizeObserver(this.scheduleUpdate)
      this.observeSizes()
    }
    if (typeof MutationObserver !== "undefined") {
      this.mutationObserver = new MutationObserver(this.handleMutations)
      this.mutationObserver.observe(this.scrollEl, { childList: true, subtree: true, characterData: true })
    }
  }

  disconnect() {
    if (this.scrollEl) this.scrollEl.removeEventListener("scroll", this.update)
    window.removeEventListener("resize", this.scheduleUpdate)
    this.resizeObserver?.disconnect()
    this.mutationObserver?.disconnect()
    this.resizeObserver = null
    this.mutationObserver = null
    if (this.frame !== null) {
      cancelAnimationFrame(this.frame)
      this.frame = null
    }
  }

  // Observe the scroll container and its direct children so content growth or
  // shrinkage (which changes scrollHeight/scrollWidth) triggers a refresh.
  observeSizes() {
    if (!this.resizeObserver) return
    this.resizeObserver.disconnect()
    this.resizeObserver.observe(this.scrollEl)
    for (const child of Array.from(this.scrollEl.children || [])) this.resizeObserver.observe(child)
  }

  handleMutations() {
    this.observeSizes()
    this.scheduleUpdate()
  }

  scheduleUpdate() {
    if (this.frame !== null) return
    this.frame = requestAnimationFrame(() => {
      this.frame = null
      this.update()
    })
  }

  update() {
    if (!this.scrollEl) return
    const { scrollTop, scrollHeight, clientHeight, scrollLeft, scrollWidth, clientWidth } = this.scrollEl
    const atTop = scrollTop <= 1
    const atBottom = scrollTop + clientHeight >= scrollHeight - 1
    const atLeft = scrollLeft <= 1
    const atRight = scrollLeft + clientWidth >= scrollWidth - 1

    this.scrollEl.toggleAttribute("data-scroll-top", atTop)
    this.scrollEl.toggleAttribute("data-scroll-bottom", atBottom)
    this.scrollEl.toggleAttribute("data-scroll-left", atLeft)
    this.scrollEl.toggleAttribute("data-scroll-right", atRight)

    if (this.hasLeftFadeTarget) this.leftFadeTarget.classList.toggle("opacity-0", atLeft)
    if (this.hasRightFadeTarget) this.rightFadeTarget.classList.toggle("opacity-0", atRight)
  }
}
