export function timerPhase(timeRemaining, duration) {
  const progress = timeRemaining / duration
  if (timeRemaining <= 0) return "zero"
  if (progress > 0.5) return "green"
  if (progress > 0.25) return "orange"
  return "red"
}

// Fraction of the ring still filled, always within 0..1. Expired, zero or
// negative durations produce an empty ring instead of NaN.
export function countdownProgress(timeRemaining, duration) {
  if (!(duration > 0) || !(timeRemaining > 0)) return 0
  return Math.min(1, timeRemaining / duration)
}

export function formatCountdown(timeRemaining) {
  const total = Math.max(0, Math.round(timeRemaining))
  return `${Math.floor(total / 60)}:${String(total % 60).padStart(2, "0")}`
}
