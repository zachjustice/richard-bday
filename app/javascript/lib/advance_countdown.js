// One round lifecycle for the results timer and its submit button. Reconnecting
// creates a new countdown for the screen, while each instance accepts one
// advance whether it came from a click or the deadline.
export class AdvanceCountdown {
  constructor(durationSeconds, now) {
    this.duration = durationSeconds
    this.remaining = durationSeconds
    this.startedAt = now
    this.state = "running"
  }

  // Report that the deadline is due. The submit event makes the transition to
  // advanced, so timed and manual submissions use the same gate.
  tick(now) {
    if (this.state !== "running") return false
    this.remaining = Math.max(0, this.duration - (now - this.startedAt) / 1000)
    return this.remaining === 0
  }

  pause() {
    if (this.state !== "running") return false
    this.state = "paused"
    return true
  }

  resume(now) {
    if (this.state !== "paused") return false
    this.state = "running"
    this.startedAt = now - (this.duration - this.remaining) * 1000
    return true
  }

  advance() {
    if (this.state === "advanced") return false
    this.state = "advanced"
    return true
  }

  get paused() {
    return this.state === "paused"
  }

  get running() {
    return this.state === "running"
  }
}
