import { Controller } from "@hotwired/stimulus"
import { MOVE_TO_END_DELAY_MS, pendingInsertionIndex } from "lib/roster_state"

// Host roster for the Answering/Voting status pages. Players who are done
// move to the end of the list after a short pause; players who reopen their
// answer move back ahead of everyone who is done. The `will-move-to-end` CSS
// animation only paces the move: a timer performs it too, so ordering still
// works when animations are disabled or never run.
export default class extends Controller {
  static targets = ["list", "count", "checkmark", "item"]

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

  initialize() {
    this.moveTimers = new Map()
  }

  connect() {
    this.boundOnAnimationEnd = this.onAnimationEnd.bind(this)
    this.listTarget.addEventListener("animationend", this.boundOnAnimationEnd)
  }

  disconnect() {
    this.listTarget.removeEventListener("animationend", this.boundOnAnimationEnd)
    this.moveTimers.forEach(timer => clearTimeout(timer))
    this.moveTimers.clear()
  }

  itemTargetConnected(el) {
    if (el.classList.contains("will-move-to-end")) {
      this.clearMoveTimer(el)
      this.moveTimers.set(el, setTimeout(() => this.moveToEnd(el), MOVE_TO_END_DELAY_MS))
    } else if (el.dataset.completed === "false") {
      this.moveAheadOfCompleted(el)
    }
  }

  itemTargetDisconnected(el) {
    this.clearMoveTimer(el)
  }

  onAnimationEnd(event) {
    if (event.animationName !== "move-to-end-delay") return
    this.moveToEnd(event.target)
  }

  // Idempotent: whichever of the timer or animationend fires first moves it.
  moveToEnd(el) {
    this.clearMoveTimer(el)
    if (!el.classList.contains("will-move-to-end")) return
    if (el.parentElement !== this.listTarget) return
    el.classList.remove("will-move-to-end", "animate-slide-in")
    this.listTarget.appendChild(el)
    requestAnimationFrame(() => el.classList.add("animate-slide-in"))
  }

  // A reopened player replaces their completed item in place, which may be
  // at the end. Put them back ahead of the players who are done.
  moveAheadOfCompleted(el) {
    if (el.parentElement !== this.listTarget) return
    const items = Array.from(this.listTarget.children).filter(item => item.dataset.completed !== undefined)
    const position = items.indexOf(el)
    const before = items.slice(0, position).map(item => item.dataset.completed === "true")
    if (!before.includes(true)) return
    const others = items.filter(item => item !== el)
    const index = pendingInsertionIndex(others.map(item => item.dataset.completed === "true"))
    this.listTarget.insertBefore(el, others[index] || null)
  }

  clearMoveTimer(el) {
    const timer = this.moveTimers.get(el)
    if (timer) clearTimeout(timer)
    this.moveTimers.delete(el)
  }
}
