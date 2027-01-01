import { Controller } from "@hotwired/stimulus"
import { visitPhase, notePhaseVersion, parseVersion } from "lib/navigate_dedupe"

// Keeps a phase page in step with the room after late or missed broadcasts.
//
// - Every time the nav-updates stream (re)connects, ask the server where this
//   player belongs: broadcasts sent while the socket was down, or before the
//   first subscription, are never replayed.
// - Submitted screens (waiting / results) also re-check after a short grace
//   period and then every few seconds, because a player's own status can lag
//   the room and Counting Votes -> Round Complete keeps the same URL.
// - Replies carry the room's phase version. A reply older than a phase the
//   client already knows, or one that lands after the page changed, is ignored.
export const SUBMITTED_GRACE_MS = 1250
export const SUBMITTED_POLL_MS = 5000

export default class extends Controller {
  static values = { roomId: Number, submittedPhase: String, phaseVersion: Number }

  connect() {
    if (this.hasPhaseVersionValue) notePhaseVersion(this.roomIdValue, this.phaseVersionValue)

    this.handleVisibilityChange = this.handleVisibilityChange.bind(this)
    document.addEventListener("visibilitychange", this.handleVisibilityChange)

    this.observeStreamConnection()

    if (this.hasSubmittedPhaseValue) {
      this.catchUpTimer = setTimeout(this.handleVisibilityChange, SUBMITTED_GRACE_MS)
      this.timer = setInterval(this.handleVisibilityChange, SUBMITTED_POLL_MS)
    }
  }

  disconnect() {
    document.removeEventListener("visibilitychange", this.handleVisibilityChange)
    this.observer?.disconnect()
    this.observer = null
    clearTimeout(this.catchUpTimer)
    clearInterval(this.timer)
    this.recheck = false
    this.request?.abort()
    this.request = null
  }

  observeStreamConnection() {
    if (typeof MutationObserver === "undefined") return

    this.observer = new MutationObserver((mutations) => {
      const connected = mutations.some((mutation) =>
        mutation.attributeName === "connected" &&
        mutation.target.matches?.("[data-nav-updates]") &&
        mutation.target.hasAttribute("connected")
      )
      if (connected) this.handleVisibilityChange()
    })
    this.observer.observe(document.documentElement, {
      attributes: true, attributeFilter: ["connected"], subtree: true
    })

    // The stream may have connected before this controller did.
    if (document.querySelector("[data-nav-updates][connected]")) this.handleVisibilityChange()
  }

  handleVisibilityChange() {
    if (document.visibilityState !== "visible") return
    if (this.request) {
      // The reply in flight may predate whatever prompted this check.
      this.recheck = true
    } else {
      this.checkNavigation()
    }
  }

  async checkNavigation() {
    const currentPath = window.location.pathname
    const params = new URLSearchParams({ current_path: currentPath })
    if (this.hasSubmittedPhaseValue) params.set("submitted_phase", this.submittedPhaseValue)

    const request = new AbortController()
    this.request = request
    this.recheck = false
    try {
      const response = await fetch(`/rooms/${this.roomIdValue}/check_navigation?${params}`, {
        signal: request.signal
      })
      const data = await response.json()

      const current = !request.signal.aborted && this.element.isConnected && window.location.pathname === currentPath
      if (data.redirect_to && current && !this.recheck) {
        visitPhase(data.redirect_to, {
          source: "check", roomId: this.roomIdValue, version: parseVersion(data.phase_version)
        })
      }
    } catch (error) {
      if (error.name !== "AbortError") console.error("Navigation check failed:", error)
    } finally {
      if (this.request === request) {
        this.request = null
        if (this.recheck && this.element.isConnected) this.handleVisibilityChange()
      }
    }
  }
}
