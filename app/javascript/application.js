// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "@rails/request.js"

import "controllers"
import $ from 'jquery';
import { visitPhase } from "lib/navigate_dedupe"
import { requestModal } from "lib/modal_stream"

// export for others scripts to use
window.$ = $;
window.jQuery = $;

Turbo.StreamActions.navigate = function () {
  visitPhase(this.target)
}

// Register custom Turbo Stream actions for modal
Turbo.StreamActions.close_modal = function () {
  requestModal(document.getElementById(this.target), "close")
}

Turbo.StreamActions.open_modal = function () {
  requestModal(document.getElementById(this.target), "open")
}
