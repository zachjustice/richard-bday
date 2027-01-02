// app/javascript/controllers/flash_messages_controller.js
import { Controller } from "@hotwired/stimulus"

const FADE_DURATION = 300

export default class extends Controller {
  static targets = ["message"]
  static values = {
    autoDismiss: { type: Number, default: 15000 }
  }

  connect() {
    this.expiryTimers = new Map()
    this.removalTimers = new Map()
    this.scheduleAutoDismiss()
  }

  disconnect() {
    this.clearTimers()
  }

  scheduleAutoDismiss() {
    this.messageTargets.forEach((message) => {
      if (this.expiryTimers.has(message) || this.removalTimers.has(message)) return

      const timer = setTimeout(() => {
        this.expiryTimers.delete(message)
        this.dismissElement(message)
      }, this.autoDismissValue)

      this.expiryTimers.set(message, timer)
    })
  }

  dismiss(event) {
    const message = event.currentTarget.closest('[data-flash-messages-target="message"]')
    this.dismissElement(message)
  }

  dismissElement(element) {
    // Ignore missing elements and ones already fading out so a manual
    // dismissal racing the expiry timer only removes the notice once.
    if (!element || !this.removalTimers || this.removalTimers.has(element)) return

    const expiry = this.expiryTimers.get(element)
    if (expiry !== undefined) {
      clearTimeout(expiry)
      this.expiryTimers.delete(element)
    }

    // Add fade-out animation
    element.style.opacity = '0'
    element.style.transform = 'translateY(-10px)'

    // Remove after animation completes
    const removal = setTimeout(() => {
      this.removalTimers.delete(element)
      element.remove()

      // If no messages left, remove container
      if (this.messageTargets.length === 0) {
        this.element.remove()
      }
    }, FADE_DURATION)

    this.removalTimers.set(element, removal)
  }

  clearTimers() {
    this.expiryTimers?.forEach(timer => clearTimeout(timer))
    this.expiryTimers?.clear()

    // Finish any fade that was interrupted so no half-hidden notice lingers.
    this.removalTimers?.forEach((timer, element) => {
      clearTimeout(timer)
      element.remove()
    })
    this.removalTimers?.clear()
  }
}
