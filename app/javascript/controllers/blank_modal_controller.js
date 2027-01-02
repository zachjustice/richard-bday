import { Controller } from "@hotwired/stimulus"
import { FocusTrap } from "concerns/focus_trap"

// Owns the blank editor modal's state. Every way of opening or closing it
// (buttons, backdrop, Escape, and the open_modal / close_modal Turbo Stream
// actions, which dispatch modal:open / modal:close) goes through open() and
// close(), so visibility, aria-hidden, the Escape handler and focus stay in sync.
export default class extends Controller {
  static targets = ["modal"]

  connect() {
    this.isOpen = false
    this.boundHandleEscape = this.handleEscape.bind(this)
    this.boundOpen = this.open.bind(this)
    this.boundClose = this.close.bind(this)
    Object.assign(this, FocusTrap)
    this.setupFocusTrap(this.modalTarget)
    this.modalTarget.addEventListener("modal:open", this.boundOpen)
    this.modalTarget.addEventListener("modal:close", this.boundClose)
  }

  disconnect() {
    this.modalTarget.removeEventListener("modal:open", this.boundOpen)
    this.modalTarget.removeEventListener("modal:close", this.boundClose)
    document.removeEventListener("keydown", this.boundHandleEscape)
    if (this.isOpen) this.deactivateFocusTrap()
    this.isOpen = false
  }

  open(event) {
    if (event) {
      event.preventDefault()
    }
    this.modalTarget.classList.remove("hidden")
    this.modalTarget.setAttribute("aria-hidden", "false")
    // Opening an already-open modal (e.g. editing another blank) must not
    // stack listeners or forget where focus should return.
    if (this.isOpen) return

    this.isOpen = true
    document.addEventListener("keydown", this.boundHandleEscape)
    this.activateFocusTrap(this.initialFocusElement())
  }

  close(event) {
    if (event) {
      event.preventDefault()
    }
    this.modalTarget.classList.add("hidden")
    this.modalTarget.setAttribute("aria-hidden", "true")
    document.removeEventListener("keydown", this.boundHandleEscape)
    if (!this.isOpen) return

    this.isOpen = false
    this.deactivateFocusTrap()
  }

  handleEscape(event) {
    if (event.key === "Escape") {
      this.close()
    }
  }

  initialFocusElement() {
    return this.modalTarget.querySelector("input[type='text']:not([disabled])")
  }
}
