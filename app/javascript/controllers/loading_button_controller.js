import { Controller } from "@hotwired/stimulus"

const SUBMIT_CONTROLS = 'button[type="submit"], button:not([type]), input[type="submit"], input[type="image"]'

// Handles loading state for submit buttons during Turbo form submissions.
//
// While a submission is in flight the controls are disabled and further
// submits of the same form are blocked, so loading feedback also prevents
// duplicate sends. When the submission ends (success or failure) each control
// gets back the disabled state it had *before* the submit, so controls that
// validation logic had disabled stay disabled.
export default class extends Controller {
  static targets = ["button"]

  connect() {
    this.form = this.element.closest("form") || this.element
    this.loading = false
    this.savedStates = null
    this.boundHandleSubmit = this.handleSubmit.bind(this)
    this.boundHandleSubmitStart = this.handleSubmitStart.bind(this)
    this.boundHandleSubmitEnd = this.handleSubmitEnd.bind(this)

    // Capture phase on the form runs before Turbo's document-level handler
    // disables the submitter, so the pre-submit eligibility can be recorded.
    this.form.addEventListener("submit", this.boundHandleSubmit, true)
    document.addEventListener("turbo:submit-start", this.boundHandleSubmitStart)
    document.addEventListener("turbo:submit-end", this.boundHandleSubmitEnd)
  }

  disconnect() {
    this.form.removeEventListener("submit", this.boundHandleSubmit, true)
    document.removeEventListener("turbo:submit-start", this.boundHandleSubmitStart)
    document.removeEventListener("turbo:submit-end", this.boundHandleSubmitEnd)
  }

  handleSubmit(event) {
    if (this.loading) {
      event.preventDefault()
      event.stopImmediatePropagation()
      return
    }
    this.savedStates = this.controls().map(control => [control, control.disabled])
  }

  handleSubmitStart(event) {
    if (event.target === this.form) {
      this.showLoading(event.detail?.formSubmission?.submitter)
    }
  }

  handleSubmitEnd(event) {
    if (event.target === this.form) {
      this.resetLoading()
    }
  }

  controls() {
    if (this.hasButtonTarget) return this.buttonTargets
    if (this.element === this.form) return Array.from(this.form.querySelectorAll(SUBMIT_CONTROLS))
    return [this.element]
  }

  showLoading(submitter = null) {
    if (!this.savedStates) {
      // No submit event was observed (e.g. a programmatic Turbo submission).
      // Turbo has already disabled the submitter, which was evidently eligible.
      this.savedStates = this.controls().map(control => [control, control === submitter ? false : control.disabled])
    }
    this.loading = true

    this.savedStates.forEach(([control]) => {
      control.disabled = true
      control.classList.add("btn-loading")

      if (control.tagName !== "INPUT" && !control.querySelector(".btn-spinner")) {
        const spinner = document.createElement("span")
        spinner.className = "btn-spinner"
        spinner.innerHTML = this.spinnerSVG()
        control.insertBefore(spinner, control.firstChild)
      }
    })
  }

  resetLoading() {
    if (!this.loading) return

    const states = this.savedStates
    this.loading = false
    this.savedStates = null

    states.forEach(([control, wasDisabled]) => {
      control.disabled = wasDisabled
      control.classList.remove("btn-loading")
      const spinner = control.tagName === "INPUT" ? null : control.querySelector(".btn-spinner")
      if (spinner) spinner.remove()
    })
  }

  spinnerSVG() {
    return `<svg class="btn-spinner-svg" viewBox="0 0 24 24" fill="none">
      <circle cx="12" cy="12" r="10"
              stroke="currentColor"
              stroke-width="3"
              stroke-linecap="round"
              stroke-dasharray="45 20"
              fill="none"/>
    </svg>`
  }
}
