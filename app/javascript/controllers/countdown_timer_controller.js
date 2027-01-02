import { Controller } from "@hotwired/stimulus"
import { countdownProgress, formatCountdown, timerPhase } from "lib/timer_phase"

// Circular countdown to a fixed deadline. The deadline is stored on the
// element the first time the countdown starts, so reconnecting (a Turbo cache
// restore or the element moving in the DOM) resumes from the same deadline
// instead of restarting, and a tab that slept catches up on its next frame.
// Phase and urgency state also live on the element so each countdown
// announces them once.
export default class extends Controller {
  static targets = ["display", "circle"]
  static values = {
    duration: { type: Number, default: 60 },
    autoStart: { type: Boolean, default: true },
    urgencyThreshold: { type: Number, default: 0 },
    urgencyScale: { type: Number, default: 1 }
  }

  connect() {
    this.duration = Math.max(0, Number(this.durationValue) || 0)
    const deadline = this.storedDeadline()
    this.timeRemaining = deadline === null ? this.duration : this.remainingUntil(deadline)
    this.currentPhase = this.element.getAttribute("data-phase")
    this.urgencyTriggered = this.element.dataset.urgency === "active"
    if (this.urgencyTriggered) this.element.style.setProperty("--urgency-scale", this.urgencyScaleValue)

    this.setupCircle()
    this.createAnnouncer()
    this.render()

    this.onVisibilityChange = () => {
      if (document.visibilityState === "visible" && this.animationFrame) this.tick()
    }
    document.addEventListener?.("visibilitychange", this.onVisibilityChange)

    if (this.autoStartValue || deadline !== null) {
      this.start()
    }
  }

  createAnnouncer() {
    this.announcer = document.createElement("span")
    this.announcer.setAttribute("role", "status")
    this.announcer.setAttribute("aria-live", "polite")
    this.announcer.setAttribute("aria-atomic", "true")
    this.announcer.className = "sr-only"
    this.element.appendChild(this.announcer)
  }

  disconnect() {
    this.stop()
    clearTimeout(this.announceTimeout)
    document.removeEventListener?.("visibilitychange", this.onVisibilityChange)
    this.announcer?.remove()
    this.announcer = null
  }

  start() {
    if (this.animationFrame) return // Already running

    if (this.storedDeadline() === null) {
      this.element.dataset.countdownTimerDeadline = String(Date.now() + this.duration * 1000)
    }
    this.animate()
  }

  stop() {
    if (this.animationFrame) {
      cancelAnimationFrame(this.animationFrame)
      this.animationFrame = null
    }
  }

  animate() {
    this.animationFrame = null
    this.tick()

    if (this.timeRemaining > 0) {
      this.animationFrame = requestAnimationFrame(() => this.animate())
    }
  }

  tick() {
    const deadline = this.storedDeadline()
    if (deadline !== null) this.timeRemaining = this.remainingUntil(deadline)
    this.render()
  }

  render() {
    this.updateDisplay()
    this.updateCircle()
    this.updateColor()
    this.checkUrgency()
  }

  storedDeadline() {
    const deadline = Number(this.element.dataset.countdownTimerDeadline)
    return this.element.dataset.countdownTimerDeadline && Number.isFinite(deadline) ? deadline : null
  }

  remainingUntil(deadline) {
    return Math.min(this.duration, Math.max(0, (deadline - Date.now()) / 1000))
  }

  setupCircle() {
    // SVG circle circumference = 2πr, where r = 45 (radius)
    this.circumference = 2 * Math.PI * 45
    this.circleTarget.style.strokeDasharray = this.circumference
  }

  updateDisplay() {
    this.displayTarget.textContent = formatCountdown(this.timeRemaining)
  }

  updateCircle() {
    const progress = countdownProgress(this.timeRemaining, this.duration)
    this.circleTarget.style.strokeDashoffset = this.circumference * (1 - progress)
  }

  updateColor() {
    const newPhase = timerPhase(this.timeRemaining, this.duration)

    this.element.setAttribute("data-phase", newPhase)

    // Announce phase changes to screen readers
    if (this.currentPhase !== newPhase) {
      this.currentPhase = newPhase
      this.announcePhaseChange(newPhase)
    }
  }

  checkUrgency() {
    if (this.urgencyThresholdValue <= 0 || this.urgencyTriggered) return
    if (this.timeRemaining <= 0 || this.timeRemaining > this.urgencyThresholdValue) return

    this.urgencyTriggered = true
    this.element.style.setProperty("--urgency-scale", this.urgencyScaleValue)
    this.element.dataset.urgency = "active"
    this.announce(`${Math.ceil(this.timeRemaining)} seconds remaining!`)
  }

  announcePhaseChange(phase) {
    const messages = {
      orange: "Warning: Half time remaining",
      red: "Urgent: Less than 25% time remaining",
      zero: "Time is up!"
    }
    if (messages[phase]) this.announce(messages[phase])
  }

  // Replace any pending message so simultaneous changes are read once.
  announce(message) {
    if (!this.announcer) return
    clearTimeout(this.announceTimeout)
    this.announcer.textContent = ""
    this.announceTimeout = setTimeout(() => {
      if (this.announcer) this.announcer.textContent = message
    }, 50)
  }
}
