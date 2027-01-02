import { Controller } from "@hotwired/stimulus"
import {
  ballotFromValues,
  ballotStatus,
  placeAnswer,
  removeAnswer,
  slotIndexOf,
  unrankedAnswers
} from "lib/ranked_ballot"

// Ranked voting UI. Keyboard, mouse drag and touch drag all edit one ballot
// model (see lib/ranked_ballot). The DOM — slot cards, the unranked list, the
// medals and the hidden rank inputs that get submitted — is always rendered
// from that ballot, so the interaction modes can never disagree.
export default class extends Controller {
  static targets = ["slot", "answer", "answersContainer", "input", "submit", "form", "placeholder", "hintText", "status"]
  static values = { maxSlots: Number, medals: Array, answerOrder: Array }

  connect() {
    // Nothing to rank: the view renders a distinct no-choice state without a
    // form, so there is no ballot to manage.
    if (!this.hasAnswersContainerTarget) {
      this.element.dataset.ballotState = "no-choices"
      return
    }

    this.listeners = new AbortController()
    this.draggingId = null
    this.dragClone = null
    this.touch = null
    this.touchClone = null
    this.selectedId = null

    // Angry-tap detection for hint shake
    this.tapTimestamps = []
    this.hintShown = false

    this.answerOrder = this.hasAnswerOrderValue && this.answerOrderValue.length > 0
      ? this.answerOrderValue.map(String)
      : this.answerTargets.map(a => a.dataset.answerId)

    // Rebuild the ballot from the hidden inputs so a reconnect (or a Turbo
    // cache restore) keeps whatever ordering was already on screen.
    this.ballot = ballotFromValues(
      this.slotTargets.map(slot => this.inputFor(slot)?.value || ""),
      this.slotTargets.length,
      this.answerOrder
    )

    this.setupDragHandlers()
    this.setupKeyboardHandlers()
    this.render()
    this.lockAnswersContainerHeight()
  }

  disconnect() {
    if (!this.listeners) return
    this.listeners.abort()
    this.listeners = null
    this.endTouch()
    this.endDrag()
    this.selectedId = null
    this.render()
  }

  // Pin the answers list to its initial height so moving answers into rank
  // slots doesn't shrink the list and open up empty space below the submit
  // button. Captures the natural rendered height (capped at the CSS max-height)
  // so it works whether the list started scrollable or shorter than the cap.
  lockAnswersContainerHeight() {
    const container = this.answersContainerTarget
    if (container.style.height) return
    const initialHeight = container.offsetHeight
    if (initialHeight > 0) {
      container.style.height = `${initialHeight}px`
    }
  }

  // --- Ballot ------------------------------------------------------------

  commit(ballot, { animate = [] } = {}) {
    this.ballot = ballot
    this.render()
    animate.forEach(id => this.pulse(this.answerFor(id)))
  }

  place(answerId, slot) {
    const slotIndex = this.slotTargets.indexOf(slot)
    if (slotIndex === -1 || !this.answerFor(answerId)) return false
    const occupant = this.ballot[slotIndex]
    const animate = occupant && occupant !== String(answerId) ? [String(answerId), occupant] : []
    this.commit(placeAnswer(this.ballot, answerId, slotIndex), { animate })
    return true
  }

  unrank(answerId) {
    if (slotIndexOf(this.ballot, answerId) === -1) return false
    this.commit(removeAnswer(this.ballot, answerId))
    return true
  }

  render() {
    const focused = document.activeElement

    this.slotTargets.forEach((slot, i) => {
      const id = this.ballot[i]
      const answer = id ? this.answerFor(id) : null
      const filled = Boolean(answer)

      slot.querySelectorAll(".ranking-answer").forEach(el => {
        if (el !== answer) this.answersContainerTarget.appendChild(el)
      })
      if (answer && answer.parentElement !== slot) slot.appendChild(answer)

      const medal = slot.querySelector(".ranking-medal")
      const points = slot.querySelector(".ranking-points")
      const placeholder = slot.querySelector(".ranking-placeholder")
      if (medal) medal.style.display = filled ? "none" : ""
      if (points) points.style.display = filled ? "none" : ""
      if (placeholder) placeholder.style.display = filled ? "none" : "block"
      slot.classList.toggle("ranking-slot-filled", filled)

      const input = this.inputFor(slot)
      if (input) input.value = filled ? id : ""
    })

    // Unranked answers go back to the list in their original order. Only move
    // elements that are out of place so focus is not disturbed needlessly.
    const container = this.answersContainerTarget
    let cursor = container.firstElementChild
    unrankedAnswers(this.ballot, this.answerOrder).forEach(id => {
      const answer = this.answerFor(id)
      if (!answer) return
      while (cursor && !cursor.classList.contains("ranking-answer")) cursor = cursor.nextElementSibling
      if (cursor === answer) {
        cursor = cursor.nextElementSibling
      } else {
        container.insertBefore(answer, cursor)
      }
    })

    this.answerTargets.forEach(answer => {
      const index = slotIndexOf(this.ballot, answer.dataset.answerId)
      this.setAnswerMedal(answer, index === -1 ? null : index + 1)
      const selected = answer.dataset.answerId === this.selectedId
      answer.classList.toggle("keyboard-selected", selected)
      answer.setAttribute("aria-selected", selected ? "true" : "false")
    })

    if (focused && focused !== document.activeElement && this.element.contains(focused)) {
      focused.focus({ preventScroll: true })
    }

    this.updateSubmitState()
  }

  updateSubmitState() {
    const status = ballotStatus(this.ballot, this.answerOrder.length)
    this.element.dataset.ballotState = status
    if (this.hasSubmitTarget) this.submitTarget.disabled = status !== "complete"
    if (this.hasStatusTarget) this.statusTarget.textContent = this.statusMessage(status)
  }

  statusMessage(status) {
    const required = Math.min(this.ballot.length, this.answerOrder.length)
    const filled = this.ballot.filter(Boolean).length
    switch (status) {
      case "no-choices": return "There are no other answers to rank this round."
      case "empty": return "No answers ranked yet."
      case "partial": return `${filled} of ${required} ranked.`
      default: return `All ${required} ranks filled.`
    }
  }

  // --- DOM helpers ---------------------------------------------------------

  answerFor(id) {
    if (id == null) return null
    return this.answerTargets.find(a => a.dataset.answerId === String(id)) || null
  }

  inputFor(slot) {
    return slot.querySelector("input[name^='rankings']")
  }

  setAnswerMedal(answer, rank) {
    let medalEl = answer.querySelector(".answer-medal")
    if (!rank) {
      medalEl?.remove()
      return
    }
    if (!medalEl) {
      medalEl = document.createElement("span")
      medalEl.className = "answer-medal"
      answer.insertBefore(medalEl, answer.firstChild)
    }
    medalEl.textContent = this.medalsValue[rank - 1] || ""
  }

  pulse(answer) {
    if (!answer) return
    answer.classList.remove("swapping")
    answer.classList.add("swapping")
    setTimeout(() => answer.classList.remove("swapping"), 200)
  }

  slotContaining(element) {
    const slot = element?.closest?.(".ranking-slot")
    return slot && this.slotTargets.includes(slot) ? slot : null
  }

  // --- Mouse drag ----------------------------------------------------------

  setupDragHandlers() {
    const signal = this.listeners.signal

    this.answerTargets.forEach(answer => {
      answer.setAttribute("draggable", "true")
      answer.addEventListener("dragstart", (e) => this.onDragStart(e, answer), { signal })
      answer.addEventListener("dragend", () => this.onDragEnd(), { signal })

      answer.addEventListener("touchstart", (e) => this.startTouch(e, answer), { passive: false, signal })
      answer.addEventListener("touchmove", (e) => this.onTouchMove(e), { passive: false, signal })
      answer.addEventListener("touchend", (e) => this.onTouchEnd(e), { signal })
      answer.addEventListener("touchcancel", () => this.cancelTouch(), { signal })
    })

    this.slotTargets.forEach(slot => {
      slot.addEventListener("dragover", (e) => this.onDragOver(e, slot), { signal })
      slot.addEventListener("dragleave", () => slot.classList.remove("drag-over"), { signal })
      slot.addEventListener("drop", (e) => this.onDrop(e, slot), { signal })
      slot.addEventListener("click", () => this.trackTap(), { signal })
    })

    this.answersContainerTarget.addEventListener("dragover", (e) => this.onDragOver(e, null), { signal })
    this.answersContainerTarget.addEventListener("drop", (e) => this.onDropToContainer(e), { signal })
    this.answersContainerTarget.addEventListener("click", () => this.trackTap(), { signal })

    if (this.hasFormTarget) {
      this.formTarget.addEventListener("submit", (e) => this.onSubmit(e), { signal })
    }
  }

  onDragStart(event, answer) {
    // Switching from keyboard to mouse drops any pending keyboard selection.
    this.clearKeyboardSelection()
    this.draggingId = answer.dataset.answerId

    event.dataTransfer.effectAllowed = "move"
    event.dataTransfer.setData("text/plain", answer.dataset.answerId)
    answer.classList.add("dragging")

    const clone = answer.cloneNode(true)
    clone.style.position = "fixed"
    clone.style.top = "0"
    clone.style.left = "-9999px"
    clone.style.opacity = "1"
    clone.style.transform = "none"
    clone.style.pointerEvents = "none"
    clone.style.zIndex = "-1"
    clone.style.width = `${answer.offsetWidth}px`
    clone.classList.remove("dragging", "keyboard-selected")
    this.applyCloneTruncation(clone)
    document.body.appendChild(clone)
    clone.offsetHeight // Force layout before using it as the drag image

    const handle = answer.querySelector(".ranking-handle")
    if (handle) {
      const answerRect = answer.getBoundingClientRect()
      const handleRect = handle.getBoundingClientRect()
      const offsetX = (handleRect.left - answerRect.left) + (handleRect.width / 2)
      const offsetY = (handleRect.top - answerRect.top) + (handleRect.height / 2)
      event.dataTransfer.setDragImage(clone, offsetX, offsetY)
    }
    this.dragClone = clone
  }

  draggedId(event) {
    return event.dataTransfer?.getData("text/plain") || this.draggingId
  }

  onDragOver(event, slot) {
    event.preventDefault()
    if (slot) slot.classList.add("drag-over")
  }

  onDrop(event, slot) {
    event.preventDefault()
    event.stopPropagation()
    slot.classList.remove("drag-over")
    this.place(this.draggedId(event), slot)
  }

  onDropToContainer(event) {
    event.preventDefault()
    this.unrank(this.draggedId(event))
  }

  onDragEnd() {
    // Cancelled drags (Escape, dropped outside) leave the ballot untouched;
    // re-render anyway so the DOM always reflects it.
    this.endDrag()
    this.render()
  }

  endDrag() {
    this.draggingId = null
    this.slotTargets.forEach(s => s.classList.remove("drag-over"))
    this.answerTargets.forEach(a => a.classList.remove("dragging"))
    if (this.dragClone) {
      this.dragClone.remove()
      this.dragClone = null
    }
  }

  // --- Touch drag ----------------------------------------------------------

  startTouch(event, answer) {
    // Only initiate drag if touch started on the drag handle
    if (!event.target.closest(".ranking-handle")) return

    event.preventDefault()
    this.clearKeyboardSelection()
    this.endTouch()

    this.touch = {
      id: answer.dataset.answerId,
      startX: event.touches[0].clientX,
      startY: event.touches[0].clientY,
      moved: false,
      target: null
    }

    document.body.style.overflow = "hidden"
    document.body.style.touchAction = "none"
    answer.classList.add("dragging")
    this.createTouchClone(answer)

    if (navigator.vibrate) navigator.vibrate(50)
  }

  createTouchClone(answer) {
    const clone = answer.cloneNode(true)
    clone.classList.remove("dragging", "keyboard-selected")
    clone.classList.add("touch-dragging")
    clone.style.position = "fixed"
    clone.style.zIndex = "9999"
    clone.style.pointerEvents = "none"
    clone.style.width = `${answer.offsetWidth}px`
    clone.style.opacity = "0.9"
    clone.style.transform = "rotate(2deg) scale(1.02)"
    clone.style.boxShadow = "0 8px 24px rgba(0,0,0,0.3)"
    this.applyCloneTruncation(clone)

    const rect = answer.getBoundingClientRect()
    clone.style.left = `${rect.left}px`
    clone.style.top = `${rect.top}px`

    document.body.appendChild(clone)
    this.touchClone = clone
  }

  applyCloneTruncation(clone) {
    const answerText = clone.querySelector(".answer-text")
    if (answerText) {
      answerText.style.overflow = "hidden"
      answerText.style.textOverflow = "ellipsis"
      answerText.style.whiteSpace = "nowrap"
      answerText.style.display = "block"
    }
  }

  onTouchMove(event) {
    if (!this.touch) return
    event.preventDefault()

    const point = event.touches[0]
    if (!this.touch.moved) {
      const dx = point.clientX - this.touch.startX
      const dy = point.clientY - this.touch.startY
      if (Math.abs(dx) > 5 || Math.abs(dy) > 5) this.touch.moved = true
    }

    if (this.touchClone) {
      this.touchClone.style.left = `${point.clientX - this.touchClone.offsetWidth / 2}px`
      this.touchClone.style.top = `${point.clientY - this.touchClone.offsetHeight / 2}px`
      this.touchClone.style.display = "none"
    }
    const element = document.elementFromPoint(point.clientX, point.clientY)
    if (this.touchClone) this.touchClone.style.display = ""

    this.slotTargets.forEach(s => s.classList.remove("drag-over"))
    const slot = this.slotContaining(element)
    if (slot) {
      slot.classList.add("drag-over")
      this.touch.target = slot
    } else if (element?.closest(".ranking-answers-scrollable")) {
      this.touch.target = this.answersContainerTarget
    } else {
      this.touch.target = null
    }
  }

  onTouchEnd(event) {
    const touch = this.touch
    if (!touch) return
    event.preventDefault()
    this.endTouch()

    if (!touch.moved) {
      this.render()
    } else if (touch.target && this.slotTargets.includes(touch.target)) {
      this.place(touch.id, touch.target)
    } else if (touch.target === this.answersContainerTarget) {
      this.unrank(touch.id) || this.render()
    } else {
      this.render()
    }
  }

  cancelTouch() {
    this.endTouch()
    this.render()
  }

  endTouch() {
    this.touch = null
    document.body.style.overflow = ""
    document.body.style.touchAction = ""
    if (this.touchClone) {
      this.touchClone.remove()
      this.touchClone = null
    }
    this.slotTargets.forEach(s => s.classList.remove("drag-over"))
    this.answerTargets.forEach(a => a.classList.remove("dragging"))
  }

  // --- Keyboard ------------------------------------------------------------

  setupKeyboardHandlers() {
    const signal = this.listeners.signal

    this.answerTargets.forEach(answer => {
      answer.setAttribute("tabindex", "0")
      answer.setAttribute("role", "option")
      answer.addEventListener("keydown", (e) => this.handleAnswerKeydown(e, answer), { signal })
    })

    this.slotTargets.forEach(slot => {
      slot.setAttribute("tabindex", "0")
      slot.setAttribute("role", "listbox")
      slot.setAttribute("aria-label", `Rank ${slot.dataset.rank} slot`)
      slot.addEventListener("keydown", (e) => this.handleSlotKeydown(e, slot), { signal })
    })
  }

  handleAnswerKeydown(event, answer) {
    switch (event.key) {
      case "Enter":
      case " ":
        event.preventDefault()
        event.stopPropagation()
        if (this.selectedId && this.selectedId !== answer.dataset.answerId && this.slotContaining(answer)) {
          // Enter on a ranked card while holding another answer targets that
          // card's slot, exactly like dropping onto it.
          this.placeSelectedAnswerInSlot(this.slotContaining(answer))
        } else {
          this.toggleAnswerSelection(answer)
        }
        break
      case "ArrowUp":
        event.preventDefault()
        event.stopPropagation()
        this.moveFocusToPreviousAnswer(answer)
        break
      case "ArrowDown":
        event.preventDefault()
        event.stopPropagation()
        this.moveFocusToNextAnswer(answer)
        break
      case "Escape":
        event.preventDefault()
        event.stopPropagation()
        this.cancelKeyboardSelection()
        break
    }
  }

  handleSlotKeydown(event, slot) {
    switch (event.key) {
      case "Enter":
      case " ":
        event.preventDefault()
        if (this.selectedId) {
          this.placeSelectedAnswerInSlot(slot)
        } else {
          const existingAnswer = slot.querySelector(".ranking-answer")
          if (existingAnswer) this.toggleAnswerSelection(existingAnswer)
        }
        break
      case "ArrowUp":
        event.preventDefault()
        this.moveFocusToPreviousSlot(slot)
        break
      case "ArrowDown":
        event.preventDefault()
        this.moveFocusToNextSlot(slot)
        break
      case "Escape":
        event.preventDefault()
        this.cancelKeyboardSelection()
        break
      case "Backspace":
      case "Delete":
        event.preventDefault()
        this.removeAnswerFromSlot(slot)
        break
    }
  }

  toggleAnswerSelection(answer) {
    const id = answer.dataset.answerId
    if (this.selectedId === id) {
      this.clearKeyboardSelection()
      this.announceToScreenReader("Selection cleared")
      return
    }

    this.selectedId = id
    this.render()

    const answerText = answer.querySelector(".answer-text")?.textContent || "Answer"
    const instruction = this.slotContaining(answer)
      ? "Press arrow keys to navigate to a different slot, or Escape to cancel"
      : "Press arrow keys to navigate to a rank slot, then Enter to place"
    this.announceToScreenReader(`${answerText} selected. ${instruction}`)
  }

  cancelKeyboardSelection() {
    if (!this.selectedId) return
    this.clearKeyboardSelection()
    this.announceToScreenReader("Selection cleared")
  }

  clearKeyboardSelection() {
    if (!this.selectedId) return
    this.selectedId = null
    this.render()
  }

  placeSelectedAnswerInSlot(slot) {
    const id = this.selectedId
    if (!id) return
    this.selectedId = null
    this.place(id, slot) || this.render()
    this.announceToScreenReader(`Answer placed in rank ${slot.dataset.rank}`)
    slot.focus()
  }

  removeAnswerFromSlot(slot) {
    const answer = slot.querySelector(".ranking-answer")
    if (!answer) return
    if (this.selectedId === answer.dataset.answerId) this.selectedId = null
    this.unrank(answer.dataset.answerId)
    slot.focus()
    this.announceToScreenReader(`Answer removed from rank ${slot.dataset.rank}`)
  }

  moveFocusToPreviousAnswer(currentAnswer) {
    const answers = this.getAllFocusableAnswers()
    const currentIndex = answers.indexOf(currentAnswer)
    const prevIndex = currentIndex > 0 ? currentIndex - 1 : answers.length - 1
    answers[prevIndex]?.focus()
  }

  moveFocusToNextAnswer(currentAnswer) {
    const answers = this.getAllFocusableAnswers()
    const currentIndex = answers.indexOf(currentAnswer)
    const nextIndex = currentIndex < answers.length - 1 ? currentIndex + 1 : 0
    answers[nextIndex]?.focus()
  }

  moveFocusToPreviousSlot(currentSlot) {
    const currentIndex = this.slotTargets.indexOf(currentSlot)
    if (currentIndex > 0) {
      this.slotTargets[currentIndex - 1].focus()
    } else {
      const answers = this.getAllFocusableAnswers()
      if (answers.length > 0) answers[answers.length - 1].focus()
    }
  }

  moveFocusToNextSlot(currentSlot) {
    const currentIndex = this.slotTargets.indexOf(currentSlot)
    if (currentIndex < this.slotTargets.length - 1) {
      this.slotTargets[currentIndex + 1].focus()
    } else {
      const answers = this.getAllFocusableAnswers()
      if (answers.length > 0) answers[0].focus()
    }
  }

  getAllFocusableAnswers() {
    return Array.from(this.element.querySelectorAll(".ranking-answer"))
  }

  announceToScreenReader(message) {
    let announcer = document.getElementById("sr-announcer")
    if (!announcer) {
      announcer = document.createElement("div")
      announcer.id = "sr-announcer"
      announcer.setAttribute("role", "status")
      announcer.setAttribute("aria-live", "polite")
      announcer.setAttribute("aria-atomic", "true")
      announcer.className = "sr-only"
      document.body.appendChild(announcer)
    }
    announcer.textContent = ""
    setTimeout(() => {
      announcer.textContent = message
    }, 50)
  }

  // --- Submit --------------------------------------------------------------

  onSubmit(event) {
    // Re-render right before submitting so the hidden rank inputs are exactly
    // the cards on screen, and refuse to submit anything but a full ballot.
    this.endDrag()
    this.endTouch()
    this.selectedId = null
    this.render()
    if (ballotStatus(this.ballot, this.answerOrder.length) !== "complete") {
      event.preventDefault()
      event.stopImmediatePropagation()
    }
  }

  trackTap() {
    if (this.hintShown) return
    if (this.ballot.some(Boolean)) return

    const now = Date.now()
    this.tapTimestamps.push(now)
    this.tapTimestamps = this.tapTimestamps.filter(t => now - t < 2000)

    if (this.tapTimestamps.length >= 5) {
      this.hintShown = true
      this.tapTimestamps = []
      if (this.hasHintTextTarget) {
        this.hintTextTarget.classList.add("animate-hint-shake")
        this.hintTextTarget.addEventListener("animationend", () => {
          this.hintTextTarget.classList.remove("animate-hint-shake")
        }, { once: true })
      }
    }
  }
}
