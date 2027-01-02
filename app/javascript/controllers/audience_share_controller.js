import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { roomCode: String }

  connect() {
    // The QR card may have connected (and announced its state) first.
    window.dispatchEvent(new CustomEvent("audience-qr-sync", { detail: { roomCode: this.roomCodeValue } }))
  }

  show(event) {
    if (this.#forThisRoom(event)) this.element.classList.remove("hidden")
  }

  hide(event) {
    if (this.#forThisRoom(event)) this.element.classList.add("hidden")
  }

  requestRestore() {
    window.dispatchEvent(new CustomEvent("audience-qr-restore", { detail: { roomCode: this.roomCodeValue } }))
  }

  #forThisRoom(event) {
    const roomCode = event?.detail?.roomCode
    return !roomCode || !this.roomCodeValue || roomCode === this.roomCodeValue
  }
}
