import { Controller } from "@hotwired/stimulus"
import { visitPhase } from "lib/navigate_dedupe"

export default class extends Controller {
  static values = { roomId: Number, submittedPhase: String }

  connect() {
    this.handleVisibilityChange = this.handleVisibilityChange.bind(this)
    document.addEventListener("visibilitychange", this.handleVisibilityChange)

    // A phase broadcast can land between the form redirect and the new
    // page's stream subscription. Only passive screens need this fallback.
    if (this.hasSubmittedPhaseValue) {
      // Allow the initial visit's one-second dedupe window to expire.
      // Counting Votes and Round Complete share the same URL.
      this.catchUpTimer = setTimeout(this.handleVisibilityChange, 1250)
      this.timer = setInterval(this.handleVisibilityChange, 5000)
    }
  }

  disconnect() {
    document.removeEventListener("visibilitychange", this.handleVisibilityChange)
    clearTimeout(this.catchUpTimer)
    clearInterval(this.timer)
    this.request?.abort()
    this.request = null
  }

  handleVisibilityChange() {
    if (document.visibilityState === "visible" && !this.request) {
      this.checkNavigation()
    }
  }

  async checkNavigation() {
    const currentPath = window.location.pathname
    const params = new URLSearchParams({ current_path: currentPath })
    if (this.hasSubmittedPhaseValue) params.set("submitted_phase", this.submittedPhaseValue)

    const request = new AbortController()
    this.request = request
    try {
      const response = await fetch(`/rooms/${this.roomIdValue}/check_navigation?${params}`, {
        signal: request.signal
      })
      const data = await response.json()

      if (data.redirect_to && !request.signal.aborted && this.element.isConnected && window.location.pathname === currentPath) {
        visitPhase(data.redirect_to)
      }
    } catch (error) {
      if (error.name !== "AbortError") console.error("Navigation check failed:", error)
    } finally {
      if (this.request === request) this.request = null
    }
  }
}
