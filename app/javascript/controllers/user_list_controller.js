import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["list", "count", "checkmark"]

  checkmarkTargetConnected() {
    this.updateCount()
  }

  checkmarkTargetDisconnected() {
    this.updateCount()
  }

  updateCount() {
    if (!this.hasCountTarget) return
    const count = String(this.checkmarkTargets.length)
    if (this.countTarget.textContent !== count) this.countTarget.textContent = count
  }

  connect() {
    this.boundOnAnimationEnd = this.onAnimationEnd.bind(this)
    this.listTarget.addEventListener("animationend", this.boundOnAnimationEnd)
  }

  disconnect() {
    this.listTarget.removeEventListener("animationend", this.boundOnAnimationEnd)
  }

  onAnimationEnd(event) {
    if (event.animationName !== "move-to-end-delay") return
    const el = event.target
    el.classList.remove("will-move-to-end", "animate-slide-in")
    this.listTarget.appendChild(el)
    requestAnimationFrame(() => el.classList.add("animate-slide-in"))
  }
}
