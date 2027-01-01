import { Controller } from "@hotwired/stimulus"
import { visitPhase, parseVersion } from "lib/navigate_dedupe"

export default class extends Controller {
  static values = { roomId: Number }
  static targets = ["icon"]

  connect() {
    this.cooldown = false
  }

  async refresh() {
    if (this.cooldown) return

    this.cooldown = true
    this.iconTarget.classList.add("animate-spin")

    const currentPath = window.location.pathname
    const url = `/rooms/${this.roomIdValue}/check_navigation?current_path=${encodeURIComponent(currentPath)}`

    let success = false
    try {
      const response = await fetch(url)
      const data = await response.json()

      // Ignore the reply if the page moved on while it was in flight, or if
      // it names a phase older than one this client has already reached.
      if (data.redirect_to && window.location.pathname === currentPath &&
          visitPhase(data.redirect_to, { source: "check", roomId: this.roomIdValue, version: parseVersion(data.phase_version) })) {
        return
      }
      success = true
    } catch (error) {
      console.error("Refresh navigation failed:", error)
    }

    this.iconTarget.classList.remove("animate-spin")
    this.flash(success ? "text-accent-green" : "text-accent-red")

    setTimeout(() => { this.cooldown = false }, 5000)
  }

  flash(colorClass) {
    this.iconTarget.classList.add(colorClass)
    setTimeout(() => { this.iconTarget.classList.remove(colorClass) }, 600)
  }
}
