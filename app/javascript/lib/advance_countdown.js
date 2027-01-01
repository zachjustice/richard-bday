// Countdown that asks for the round advance at most once. Pausing freezes the
// remaining time, and after an advance (automatic or a manual click) the
// countdown never asks again, so the host screen cannot send a second,
// delayed advance for the same round.
export class AdvanceCountdown {
  constructor(durationSeconds, now) {
    this.duration = durationSeconds
    this.remaining = durationSeconds
    this.startedAt = now
    this.paused = false
    this.advanced = false
  }

  // Returns true exactly once: the first tick at or after the deadline while
  // running and not yet advanced.
  tick(now) {
    if (this.paused || this.advanced) return false
    this.remaining = Math.max(0, this.duration - (now - this.startedAt) / 1000)
    if (this.remaining > 0) return false
    this.advanced = true
    return true
  }

  pause() {
    if (this.paused || this.advanced) return false
    this.paused = true
    return true
  }

  resume(now) {
    if (!this.paused || this.advanced) return false
    this.paused = false
    this.startedAt = now - (this.duration - this.remaining) * 1000
    return true
  }

  // Record an advance made by other means (e.g. the host clicked the button).
  // Returns false when an advance was already sent.
  claim() {
    if (this.advanced) return false
    this.advanced = true
    return true
  }

  get running() {
    return !this.paused && !this.advanced && this.remaining > 0
  }
}
