// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "@rails/request.js"

import "controllers"
import $ from 'jquery';
import { visitPhase, parseVersion } from "lib/navigate_dedupe"

// export for others scripts to use
window.$ = $;
window.jQuery = $;

// Phase broadcasts carry the room's phase version; direct replies to a
// request do not and are always followed.
Turbo.StreamActions.navigate = function () {
  const version = parseVersion(this.getAttribute("phase-version"))
  const roomId = parseVersion(this.getAttribute("room-id"))
  if (version == null || roomId == null) {
    visitPhase(this.target)
  } else {
    visitPhase(this.target, { source: "broadcast", roomId, version })
  }
}

// Register custom Turbo Stream actions for modal
Turbo.StreamActions.close_modal = function () {
  const modalElement = document.querySelector(`#${this.target}`)
  if (modalElement) {
    modalElement.classList.add("hidden")
  }
}

Turbo.StreamActions.open_modal = function () {
  const modalElement = document.querySelector(`#${this.target}`)
  if (modalElement) {
    modalElement.classList.remove("hidden")
    const firstInput = modalElement.querySelector("input[type='text']")
    if (firstInput) {
      setTimeout(() => firstInput.focus(), 100)
    }
  }
}
