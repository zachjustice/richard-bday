import { Controller } from "@hotwired/stimulus"

const CONFIRMATION_MS = 1500

export default class extends Controller {
  connect() {
    this.confirmations = new Map()
  }

  disconnect() {
    for (const button of [...this.confirmations.keys()]) this.restore(button)
  }

  copy(event) {
    const button = event.currentTarget
    const code = button.dataset.roomCode

    this.copyToClipboard(code).then(() => {
      this.showConfirmation(button)
    }).catch(err => {
      console.error("Failed to copy:", err)
    })
  }

  // Rapid copies extend a single confirmation: the label captured before the
  // first copy is kept, and only the latest timer restores it.
  showConfirmation(button) {
    const pending = this.confirmations.get(button)
    if (pending) clearTimeout(pending.timer)

    const originalText = pending ? pending.originalText : button.textContent
    button.textContent = "✓"
    button.style.background = "rgba(255, 255, 255, 0.5)"

    const timer = setTimeout(() => this.restore(button), CONFIRMATION_MS)
    this.confirmations.set(button, { originalText, timer })
  }

  restore(button) {
    const pending = this.confirmations.get(button)
    if (!pending) return

    clearTimeout(pending.timer)
    this.confirmations.delete(button)
    button.textContent = pending.originalText
    button.style.background = ""
  }

  // Clipboard API is blocked inside iframes (e.g. Discord activity) due to
  // permissions policy. Fall back to execCommand for those environments.
  async copyToClipboard(text) {
    if (navigator.clipboard?.writeText) {
      try {
        return await navigator.clipboard.writeText(text)
      } catch { /* fall through */ }
    }

    const textarea = document.createElement("textarea")
    textarea.value = text
    textarea.style.position = "fixed"
    textarea.style.opacity = "0"
    document.body.appendChild(textarea)
    try {
      textarea.select()
      if (!document.execCommand("copy")) {
        throw new Error("Copy command was rejected")
      }
    } finally {
      document.body.removeChild(textarea)
    }
  }
}
