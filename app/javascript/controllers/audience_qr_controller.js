import { Controller } from "@hotwired/stimulus"
import { isDismissed, setDismissed } from "lib/audience_qr_state"

export default class extends Controller {
  static values = { roomCode: String }
  static targets = ["image", "retry"]

  connect() {
    this.generation = (this.generation ?? 0) + 1
    this.pending = null
    if (isDismissed(this.roomCodeValue)) {
      this.#hide()
      return
    }
    this.generateQrCode()
  }

  disconnect() {
    // Invalidate any in-flight load so a late result never touches this view.
    this.generation = (this.generation ?? 0) + 1
    this.pending = null
  }

  loadQrLibrary() {
    return import("@nuintun/qrcode")
  }

  generateQrCode() {
    if (!this.hasImageTarget) return Promise.resolve(false)
    const image = this.imageTarget
    if (image.getAttribute("src")) return Promise.resolve(true)
    if (this.pending && this.pending.image === image) return this.pending.promise

    const token = { image, generation: this.generation, roomCode: this.roomCodeValue }
    this.pending = token
    this.#setFailed(false)
    token.promise = this.#load(token)
    return token.promise
  }

  retry() {
    return this.generateQrCode()
  }

  dismiss() {
    setDismissed(this.roomCodeValue, true)
    this.#hide()
  }

  restore(event) {
    if (!this.#forThisRoom(event)) return
    setDismissed(this.roomCodeValue, false)
    this.element.style.display = ""
    this.#announce("audience-qr-restored")
    this.generateQrCode()
  }

  // A share button that connects after this card asks for the current state.
  sync(event) {
    if (!this.#forThisRoom(event)) return
    this.#announce(isDismissed(this.roomCodeValue) ? "audience-qr-dismissed" : "audience-qr-restored")
  }

  async #load(token) {
    let url = null
    try {
      const { Byte, Encoder } = await this.loadQrLibrary()
      if (!this.#current(token)) return false
      const encoder = new Encoder({ level: "H" })
      const qrcode = encoder.encode(new Byte(`${window.location.origin}/${token.roomCode}`))
      url = qrcode.toDataURL(4, { margin: 0, background: [255, 255, 255] })
    } catch (error) {
      if (this.#current(token)) {
        this.pending = null
        this.#setFailed(true)
      }
      console.warn("Audience QR code failed to load", error)
      return false
    }
    if (!this.#current(token)) return false
    this.pending = null
    token.image.src = url
    return true
  }

  #current(token) {
    return this.pending === token &&
      token.generation === this.generation &&
      token.roomCode === this.roomCodeValue &&
      token.image.isConnected !== false &&
      this.element.isConnected !== false
  }

  #setFailed(failed) {
    if (failed) {
      this.element.setAttribute("data-audience-qr-failed", "")
    } else {
      this.element.removeAttribute("data-audience-qr-failed")
    }
    if (this.hasRetryTarget) this.retryTarget.hidden = !failed
  }

  #hide() {
    this.element.style.display = "none"
    this.#announce("audience-qr-dismissed")
  }

  #announce(name) {
    window.dispatchEvent(new CustomEvent(name, { detail: { roomCode: this.roomCodeValue } }))
  }

  #forThisRoom(event) {
    const roomCode = event?.detail?.roomCode
    return !roomCode || roomCode === this.roomCodeValue
  }
}
