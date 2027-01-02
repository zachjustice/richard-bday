import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["message"]
  static values = {
    interval: { type: Number, default: 15000 }
  }

  connect() {
    this.currentIndex = 0
    this.startCycling()
  }

  disconnect() {
    this.stopCycling()
  }

  startCycling() {
    this.stopCycling()
    // Nothing to rotate with fewer than two messages.
    if (this.messageTargets.length < 2) return

    this.timer = setInterval(() => {
      this.showNext()
    }, this.intervalValue)
  }

  stopCycling() {
    if (this.timer) {
      clearInterval(this.timer)
    }
    this.timer = null
  }

  showNext() {
    const messages = this.messageTargets
    if (messages.length < 2) {
      this.stopCycling()
      messages[0]?.classList.add("active")
      return
    }

    messages[this.currentIndex % messages.length]?.classList.remove("active")
    this.currentIndex = (this.currentIndex + 1) % messages.length
    messages[this.currentIndex].classList.add("active")
  }
}
