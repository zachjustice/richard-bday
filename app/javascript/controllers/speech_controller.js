import { Controller } from "@hotwired/stimulus"

// Story narration replay policy:
// - The Read Aloud button toggles. Activating it while the story is being
//   narrated stops narration; activating it while idle starts the story again
//   from the beginning.
// - Any speech already queued in the browser is cancelled before a new
//   narration starts, so repeated activation never stacks utterances.
// - Leaving the story (controller disconnect, Turbo navigation, or the page
//   being hidden/unloaded) cancels pending narration.
// - Browsers without speech synthesis get a disabled button instead of an
//   alert, and the rest of the page keeps working.
const IDLE_LABEL = "🔊 Read Aloud"
const SPEAKING_LABEL = "⏹ Stop Reading"
const UNSUPPORTED_LABEL = "🔇 Read Aloud unavailable"

export default class extends Controller {
  static targets = ["button"]
  static values = {
    text: String
  }

  connect() {
    this.utterance = null
    this.stop = this.stop.bind(this)
    if (!this.supported) {
      this.markUnsupported()
      return
    }
    window.addEventListener("pagehide", this.stop)
    this.render()
  }

  disconnect() {
    if (typeof window !== "undefined" && window.removeEventListener) {
      window.removeEventListener("pagehide", this.stop)
    }
    this.stop()
  }

  get supported() {
    return typeof window !== "undefined" &&
      "speechSynthesis" in window &&
      typeof window.SpeechSynthesisUtterance === "function"
  }

  get speaking() {
    return this.utterance !== null
  }

  speak() {
    if (!this.supported) {
      this.markUnsupported()
      return
    }

    if (this.speaking) {
      this.stop()
      return
    }

    if (!this.textValue) {
      console.warn("No text provided for speech")
      return
    }

    const synth = window.speechSynthesis
    synth.cancel()

    const utterance = new window.SpeechSynthesisUtterance(this.textValue)
    const finished = () => {
      if (this.utterance !== utterance) return
      this.utterance = null
      this.render()
    }
    utterance.onend = finished
    utterance.onerror = finished

    this.utterance = utterance
    this.render()
    synth.speak(utterance)
  }

  stop() {
    if (!this.speaking) return
    this.utterance = null
    if (this.supported) window.speechSynthesis.cancel()
    this.render()
  }

  render() {
    if (!this.hasButtonTarget) return
    this.buttonTarget.textContent = this.speaking ? SPEAKING_LABEL : IDLE_LABEL
    this.buttonTarget.setAttribute("aria-pressed", this.speaking ? "true" : "false")
  }

  markUnsupported() {
    if (!this.hasButtonTarget) return
    this.buttonTarget.disabled = true
    this.buttonTarget.textContent = UNSUPPORTED_LABEL
    this.buttonTarget.setAttribute("title", "Your browser does not support text-to-speech.")
  }
}
