import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { roomId: Number, submittedPhase: String }

  connect() {
    this.handleVisibilityChange = this.handleVisibilityChange.bind(this)
    document.addEventListener("visibilitychange", this.handleVisibilityChange)

    // A phase broadcast can land between the form redirect and the new
    // page's stream subscription. Only passive screens need this fallback.
    if (this.hasSubmittedPhaseValue) {
      this.timer = setInterval(this.handleVisibilityChange, 5000)
    }
  }

  disconnect() {
    document.removeEventListener("visibilitychange", this.handleVisibilityChange)
    clearInterval(this.timer)
    this.request?.abort()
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

    this.request = new AbortController()
    try {
      const response = await fetch(`/rooms/${this.roomIdValue}/check_navigation?${params}`, {
        signal: this.request.signal
      })
      const data = await response.json()

      if (data.redirect_to && this.element.isConnected && window.location.pathname === currentPath) {
        Turbo.visit(data.redirect_to)
      }
    } catch (error) {
      if (error.name !== "AbortError") console.error("Navigation check failed:", error)
    } finally {
      this.request = null
    }
  }
}
