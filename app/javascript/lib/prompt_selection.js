// State helpers for the blank editor's prompt picker.
//
// PromptSelection remembers which existing prompts the editor chose, even when
// the current tag filter hides them, so every choice is still submitted.
// PromptSearch tags each search so a slow response for old tags cannot
// replace the results for the tags currently typed.

export class PromptSelection {
  constructor(ids = []) {
    this.ids = new Set()
    ids.forEach(id => this.add(id))
  }

  static normalize(id) {
    if (id === null || id === undefined) return null
    const value = String(id).trim()
    return value.length > 0 ? value : null
  }

  add(id) {
    const value = PromptSelection.normalize(id)
    if (value) this.ids.add(value)
  }

  remove(id) {
    const value = PromptSelection.normalize(id)
    if (value) this.ids.delete(value)
  }

  set(id, selected) {
    selected ? this.add(id) : this.remove(id)
  }

  has(id) {
    const value = PromptSelection.normalize(id)
    return value !== null && this.ids.has(value)
  }

  get size() {
    return this.ids.size
  }

  toArray() {
    return Array.from(this.ids)
  }

  // Selected ids that have no visible checkbox and need a hidden input.
  hiddenIds(visibleIds = []) {
    const visible = new Set(visibleIds.map(id => PromptSelection.normalize(id)))
    return this.toArray().filter(id => !visible.has(id))
  }
}

export class PromptSearch {
  constructor() {
    this.generation = 0
  }

  // Start a search (or invalidate pending ones) and get its token.
  begin() {
    this.generation += 1
    return this.generation
  }

  cancel() {
    this.begin()
  }

  isCurrent(token) {
    return token === this.generation
  }
}

// Parse a comma-separated tag string into normalized tags.
export function parseTags(value) {
  return String(value || "")
    .split(",")
    .map(tag => tag.trim().toLowerCase())
    .filter(tag => tag.length > 0)
}

// Prompts sharing at least one tag, most shared tags first.
export function matchPrompts(prompts, tags) {
  const wanted = new Set(tags)
  const scored = prompts
    .map(prompt => ({
      prompt,
      score: parseTags(prompt.tags).filter(tag => wanted.has(tag)).length
    }))
    .filter(entry => entry.score > 0)

  return scored
    .sort((a, b) => b.score - a.score)
    .map(entry => entry.prompt)
}
