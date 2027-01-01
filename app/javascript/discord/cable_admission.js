// Keeps a Discord activity's ActionCable connection admitted across reconnects.
//
// Cable tickets from POST /cable/auth are short-lived and single-use, so the
// ticket baked into the first WebSocket URL is useless by the time
// ActionCable's monitor reconnects. This wraps the connection's open() so every
// (re)connect first exchanges the activity token for a fresh ticket:
//
// - "ok"      → store the ticket and open the socket with it
// - "expired" → the activity itself is no longer valid; stop reconnecting and
//               let the caller offer recovery (relaunch)
// - "error"   → transient failure; keep the monitor polling so it retries
//
// Concurrent open() calls (subscriptions, monitor, visibility changes) share a
// single in-flight ticket request.
//
// No imports so it can be unit tested under Deno.
export function installAdmissionRenewal(connection, { fetchTicket, onTicket, onExpired }) {
  const openWithTicket = connection.open.bind(connection)
  let pending = null
  let expired = false

  const open = function() {
    if (expired) return false
    if (connection.isActive()) return openWithTicket()
    if (pending) return true

    pending = new Promise((resolve) => resolve(fetchTicket()))
      .then((result) => {
        if (result?.status === "ok" && result.ticket) {
          onTicket(result.ticket)
          openWithTicket()
        } else if (result?.status === "expired") {
          expired = true
          connection.monitor.stop()
          onExpired()
        } else {
          connection.monitor.start()
        }
      }, () => {
        connection.monitor.start()
      })
      .finally(() => {
        pending = null
      })

    return true
  }

  // ActionCable binds open() in its constructor and calls this.open from
  // reopen(), consumer.connect() and ensureActiveConnection().
  connection.open = open

  return {
    get pending() { return pending },
    get expired() { return expired }
  }
}
