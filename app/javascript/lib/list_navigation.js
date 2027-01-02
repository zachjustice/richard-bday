// Keyboard navigation helpers for filterable option lists.

// Returns the next highlighted index after moving `delta` steps, clamped to
// the list. An empty list never has a highlighted option, so this returns -1
// instead of pointing at an option that does not exist.
export function stepIndex(current, delta, length) {
  if (!Number.isInteger(length) || length <= 0) return -1
  const start = Number.isInteger(current) && current >= 0 && current < length ? current : -1
  if (start === -1) return delta < 0 ? length - 1 : 0
  return Math.min(Math.max(start + delta, 0), length - 1)
}

// Returns the option at `index`, or null when the index does not point at a
// real option (e.g. the list is empty or was re-rendered with fewer items).
export function optionAt(options, index) {
  if (!options || !Number.isInteger(index) || index < 0 || index >= options.length) return null
  return options[index] || null
}
