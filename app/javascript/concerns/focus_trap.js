// Reusable focus trap mixin for modal controllers
// Usage: Object.assign(this, FocusTrap) in connect(), then call setupFocusTrap(modalElement)

export const FocusTrap = {
  setupFocusTrap(modalElement) {
    this.focusTrapModal = modalElement
    this.previouslyFocusedElement = null
    this.boundTrapFocus = this.trapFocus.bind(this)
  },

  // initialFocus: optional element to focus instead of the first focusable one
  activateFocusTrap(initialFocus = null) {
    this.previouslyFocusedElement = document.activeElement
    this.focusTrapModal.addEventListener("keydown", this.boundTrapFocus)

    // Focus after a short delay, unless the modal closes first
    clearTimeout(this.focusTrapTimer)
    this.focusTrapTimer = setTimeout(() => {
      const target = initialFocus && initialFocus.isConnected ? initialFocus : this.getFocusableElements()[0]
      if (target) target.focus()
    }, 100)
  },

  deactivateFocusTrap() {
    clearTimeout(this.focusTrapTimer)
    if (this.focusTrapModal) {
      this.focusTrapModal.removeEventListener("keydown", this.boundTrapFocus)
    }
    const previous = this.previouslyFocusedElement
    this.previouslyFocusedElement = null
    // The opener may have been replaced (e.g. a re-rendered blank row)
    if (previous && previous.isConnected !== false && typeof previous.focus === "function") {
      previous.focus()
    }
  },

  trapFocus(event) {
    if (event.key !== "Tab") return

    const focusable = this.getFocusableElements()
    if (focusable.length === 0) return

    const first = focusable[0]
    const last = focusable[focusable.length - 1]

    if (event.shiftKey && document.activeElement === first) {
      event.preventDefault()
      last.focus()
    } else if (!event.shiftKey && document.activeElement === last) {
      event.preventDefault()
      first.focus()
    }
  },

  getFocusableElements() {
    const selector = [
      'button:not([disabled])',
      '[href]',
      'input:not([disabled])',
      'select:not([disabled])',
      'textarea:not([disabled])',
      '[tabindex]:not([tabindex="-1"])'
    ].join(", ")

    return Array.from(this.focusTrapModal.querySelectorAll(selector))
      .filter(el => !el.closest(".hidden") && el.offsetParent !== null)
  }
}
