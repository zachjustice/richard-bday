import { discordActivity } from "discord/sdk"
import { installAdmissionRenewal } from "discord/cable_admission"
import { createConsumer } from "@rails/actioncable"

export async function createDiscordCable({ onExpired } = {}) {
  // Discord's CDN (discordsays.com) requires the /.proxy prefix so the WebSocket
  // satisfies the iframe CSP. With Activity URL Override (e.g. https://localhost:3000),
  // the iframe loads our server directly — no proxy, so connect to /cable straight.
  const usingDiscordProxy = window.location.hostname.endsWith(".discordsays.com")
  const path = usingDiscordProxy ? "/.proxy/cable" : "/cable"

  // The URL is evaluated on every (re)connect, so it always carries the ticket
  // fetched for that attempt.
  let cableToken = null
  const consumer = createConsumer(() => `${path}?cable_token=${encodeURIComponent(cableToken || "")}`)

  installAdmissionRenewal(consumer.connection, {
    fetchTicket: () => discordActivity.requestCableToken(),
    onTicket: (ticket) => { cableToken = ticket },
    onExpired: () => onExpired?.()
  })

  // Connect this consumer to Turbo so <turbo-cable-stream-source> elements work
  const { cable } = await import("@hotwired/turbo-rails")
  cable.setConsumer(consumer)

  return consumer
}
