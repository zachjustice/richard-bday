import { discordActivity } from "discord/sdk"
import { setupDiscordFetch, setupDiscordTurbo } from "discord/fetch"
import { createDiscordCable } from "discord/cable"
import { patchUrlMappings } from "@discord/embedded-app-sdk"
import { adapters } from "@rails/actioncable"

// Discord passes instance/frame params on the launch URL. Turbo navigation
// replaces it, so remember it to relaunch (re-authenticate) later.
const launchUrl = window.location.href

// Shown when the activity token has expired or been revoked (e.g. the same
// account launched the activity elsewhere). Live updates can't resume without
// re-authenticating, so offer a relaunch instead of silently going stale.
let activityExpired = false

function showActivityExpired() {
  activityExpired = true
  if (document.getElementById("discord-expired")) return

  const overlay = document.createElement("div")
  overlay.id = "discord-expired"
  overlay.setAttribute("role", "alertdialog")
  overlay.setAttribute("aria-labelledby", "discord-expired-title")
  overlay.className = "fixed inset-0 z-easter-egg flex items-center justify-center bg-black/50"
  overlay.innerHTML = `
    <div class="card-primary p-8 text-center max-w-sm">
      <h1 id="discord-expired-title" class="text-2xl font-bold text-ink mb-4">Connection expired</h1>
      <p class="text-ink/70 mb-4">Your Blanksies session ended, so live updates stopped. Reconnect to pick up where you left off.</p>
      <button type="button" class="btn-primary" data-discord-relaunch>Reconnect</button>
    </div>`
  overlay.querySelector("[data-discord-relaunch]").addEventListener("click", () => {
    window.location.assign(launchUrl)
  })
  document.body.appendChild(overlay)
  overlay.querySelector("[data-discord-relaunch]").focus()
}

// Turbo replaces <body> on navigation; keep the recovery prompt visible.
document.addEventListener("turbo:load", () => {
  if (activityExpired) showActivityExpired()
})

async function initializeDiscordActivity() {
  const clientIdMeta = document.querySelector('meta[name="discord-client-id"]')
  if (!clientIdMeta) return

  const clientId = clientIdMeta.content
  const loadingEl = document.getElementById("discord-loading")
  const errorEl = document.getElementById("discord-error")

  try {
    await discordActivity.initialize(clientId)
    const auth = await discordActivity.authenticate()

    // Patch WebSocket/fetch/XHR to route through Discord's proxy so connections
    // comply with the iframe CSP (which only allows *.discordsays.com).
    const cableUrl = discordActivity.getCableUrl()
    if (cableUrl) {
      const target = new URL(cableUrl).host
      patchUrlMappings([{ prefix: '/', target: target }])
      // ActionCable captures WebSocket at module load time, before patchUrlMappings
      // runs. Update its reference so it uses Discord's proxy-aware WebSocket.
      adapters.WebSocket = window.WebSocket
    }

    setupDiscordFetch()
    setupDiscordTurbo()

    // Replace default ActionCable consumer with token-based one
    const { Turbo } = await import("@hotwired/turbo-rails")
    window.discordCable = await createDiscordCable({ onExpired: showActivityExpired })

    if (loadingEl) loadingEl.classList.add("hidden")

    // Navigate to the player lobby
    Turbo.visit(`/rooms`)
  } catch (error) {
    console.error("Discord Activity initialization failed:", error)
    if (loadingEl) loadingEl.classList.add("hidden")
    if (errorEl) {
      errorEl.classList.remove("hidden")
      const msgEl = errorEl.querySelector("#discord-error-message")
      if (msgEl) msgEl.textContent = "Failed to connect to Discord. Please try again."
    }
  }
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", initializeDiscordActivity)
} else {
  initializeDiscordActivity()
}
