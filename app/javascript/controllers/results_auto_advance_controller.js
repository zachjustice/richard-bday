import { Controller } from "@hotwired/stimulus"
import { timerPhase } from "lib/timer_phase"
import { AdvanceCountdown } from "lib/advance_countdown"

export default class extends Controller {
  static targets = ["display", "circle", "form", "pauseIcon", "playIcon", "timerButton"]
  static values = {
    duration: { type: Number, default: 15 },
    seeded: { type: Boolean, default: false }
  }

  connect() {
    this.countdown = new AdvanceCountdown(this.durationValue, Date.now())
    this.circumference = 2 * Math.PI * 45
    this.circleTarget.style.strokeDasharray = this.circumference
    this.circleTarget.style.strokeDashoffset = 0
    this.updateDisplay()

    this._onKeydown = this._handleKeydown.bind(this)
    document.addEventListener("keydown", this._onKeydown)

    // A manual click and the countdown share one advance per round.
    this._onSubmit = this._handleSubmit.bind(this)
    this.formTarget.addEventListener("submit", this._onSubmit)

    if (this.seededValue) return

    this.animate()
  }

  disconnect() {
    this.stopAnimation()
    document.removeEventListener("keydown", this._onKeydown)
    this.formTarget.removeEventListener("submit", this._onSubmit)
  }

  get paused() {
    return this.countdown.paused
  }

  toggle() {
    if (this.paused) {
      this.resume()
    } else {
      this.pause()
    }
  }

  pause() {
    if (!this.countdown.pause()) return
    this.stopAnimation()

    this.timerButtonTarget.setAttribute("data-paused", "")
    this.pauseIconTarget.classList.add("hidden")
    this.playIconTarget.classList.remove("hidden")
    this.timerButtonTarget.setAttribute("aria-label", "Resume auto-advance timer")
  }

  resume() {
    if (!this.countdown.resume(Date.now())) return

    this.timerButtonTarget.removeAttribute("data-paused")
    this.playIconTarget.classList.add("hidden")
    this.pauseIconTarget.classList.remove("hidden")
    this.timerButtonTarget.setAttribute("aria-label", "Pause auto-advance timer")
    if (!this.seededValue) this.animate()
  }

  animate() {
    const due = this.countdown.tick(Date.now())

    this.updateDisplay()
    this.updateCircle()
    this.updateColor()

    if (due) {
      this.animationFrame = null
      this.formTarget.requestSubmit()
    } else if (this.countdown.running) {
      this.animationFrame = requestAnimationFrame(() => this.animate())
    }
  }

  stopAnimation() {
    if (this.animationFrame) {
      cancelAnimationFrame(this.animationFrame)
      this.animationFrame = null
    }
  }

  updateDisplay() {
    this.displayTarget.textContent = Math.ceil(this.countdown.remaining)
  }

  updateCircle() {
    const progress = this.countdown.remaining / this.durationValue
    const offset = this.circumference * (1 - progress)
    this.circleTarget.style.strokeDashoffset = offset
  }

  updateColor() {
    const phase = timerPhase(this.countdown.remaining, this.durationValue)
    this.timerButtonTarget.setAttribute("data-phase", phase)
  }

  _handleSubmit(event) {
    // The first submit (countdown or click) is the round's one advance. It
    // also stops the countdown; any later submit from this screen is dropped.
    if (this._sent) {
      event.preventDefault()
      return
    }
    this._sent = true
    this.countdown.claim()
    this.stopAnimation()
  }

  _handleKeydown(event) {
    if (event.key !== " ") return

    const tag = event.target.tagName
    if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || tag === "BUTTON") return
    if (event.target.isContentEditable) return
    if (!this.element.contains(document.activeElement) && document.activeElement !== document.body) return

    event.preventDefault()
    this.toggle()
  }
}
