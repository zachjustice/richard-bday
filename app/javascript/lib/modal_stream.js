// Open or close a modal from a Turbo Stream action.
//
// The modal's controller owns visibility, aria-hidden, the Escape handler and
// the focus trap, so the stream dispatches "modal:open" / "modal:close" on the
// modal element for the controller to handle. A controller that handles it
// calls preventDefault(); otherwise the visible state is still kept consistent.
export function requestModal(element, action) {
  if (!element) return false

  const event = new CustomEvent(`modal:${action}`, { bubbles: true, cancelable: true })
  const unhandled = element.dispatchEvent(event)
  if (unhandled) {
    const open = action === "open"
    element.classList.toggle("hidden", !open)
    element.setAttribute("aria-hidden", open ? "false" : "true")
  }
  return true
}
