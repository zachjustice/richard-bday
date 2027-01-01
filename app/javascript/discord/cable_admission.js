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
  let state = { mode: "idle" }

  function admitTicket(ticket) {
    onTicket(ticket)
    state = { mode: "idle" }
    openWithTicket()
  }

  function retryAdmission() {
    state = { mode: "idle" }
    connection.monitor.start()
  }

  function expireAdmission() {
    state = { mode: "expired" }
    connection.monitor.stop()
    onExpired()
  }

  function requestAdmission() {
    const pending = new Promise((resolve) => resolve(fetchTicket()))
      .then((result) => {
        if (result?.status === "ok" && result.ticket) {
          admitTicket(result.ticket)
        } else if (result?.status === "expired") {
          expireAdmission()
        } else {
          retryAdmission()
        }
      }, retryAdmission)

    state = { mode: "fetching", pending }
  }

  const open = function() {
    if (state.mode === "expired") return false
    if (connection.isActive()) return openWithTicket()
    if (state.mode === "fetching") return true

    requestAdmission()
    return true
  }

  // ActionCable binds open() in its constructor and calls this.open from
  // reopen(), consumer.connect() and ensureActiveConnection().
  connection.open = open

  return {
    get state() { return state.mode },
    get pending() { return state.mode === "fetching" ? state.pending : null },
    get expired() { return state.mode === "expired" }
  }
}
