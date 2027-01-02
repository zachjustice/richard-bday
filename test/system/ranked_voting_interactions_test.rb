require "application_system_test_case"

# Keyboard, mouse drag and touch drag all edit one ranked ballot. These tests
# mix the modes and check that the slots, the unranked list and the submitted
# hidden inputs never disagree.
class RankedVotingInteractionsTest < ApplicationSystemTestCase
  setup do
    suffix = SecureRandom.hex(4)

    @room = Room.create!(code: "ri#{suffix}", status: RoomStatus::WaitingRoom, voting_style: "ranked_top_3")
    @story = Story.create!(title: "RI Story", text: "A {1} walked into a bar.", original_text: "A {1} walked into a bar.", published: true)
    @blank = Blank.create!(tags: "noun", story: @story)
    @editor = Editor.create!(username: "ri#{suffix}", email: "ri#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @prompt = Prompt.create!(description: "Name something funny", tags: "noun", creator: @editor)
  end

  test "keyboard, drag and touch moves keep one ordering that matches the submitted ranks" do
    a, b, c, d = sign_in_and_setup_voting(%w[Banana Cactus Dinosaur Eel])
    open_voting_page
    assert_ballot [ nil, nil, nil ], state: "empty"

    keyboard_place(a, 1)
    assert_ballot [ a, nil, nil ], state: "partial"

    # Switching to mouse drag: drop b on rank 1 sends a back to the list.
    drag_to_slot(b, 1)
    assert_ballot [ b, nil, nil ]

    touch_to_slot(a, 3)
    assert_ballot [ b, nil, a ]

    # Swap two ranked answers by keyboard, then by drag, then by touch.
    keyboard_place(a, 1)
    assert_ballot [ a, nil, b ]
    drag_to_slot(b, 2)
    assert_ballot [ a, b, nil ]
    touch_to_slot(a, 2)
    assert_ballot [ b, a, nil ]

    # Dragging a ranked answer back to the list unranks it.
    drag_to_list(b)
    assert_ballot [ nil, a, nil ]

    keyboard_place(c, 1)
    touch_to_slot(d, 3)
    assert_ballot [ c, a, d ], state: "complete"
    assert_no_selector "[data-ranked-voting-target='submit'][disabled]"

    click_button "Submit Rankings"
    assert_current_path game_prompt_results_path(@game_prompt)

    votes = Vote.where(user: @player, game_prompt: @game_prompt).order(:rank).pluck(:rank, :answer_id)
    assert_equal [ [ 1, c.id ], [ 2, a.id ], [ 3, d.id ] ], votes
  end

  test "a keyboard selection is cancelled when another mode starts a move" do
    a, b, = sign_in_and_setup_voting(%w[Banana Cactus Dinosaur])
    open_voting_page

    answer_el(a).send_keys(:enter)
    assert_selector "[data-answer-id='#{a.id}'].keyboard-selected"

    drag_to_slot(b, 1)
    assert_no_selector ".keyboard-selected"
    assert_ballot [ b, nil, nil ]

    # Enter on a slot now selects its occupant instead of placing the stale selection.
    find("[data-rank='2']").send_keys(:enter)
    assert_ballot [ b, nil, nil ]

    answer_el(a).send_keys(:enter)
    touch_to_slot(b, 2)
    assert_no_selector ".keyboard-selected"
    assert_ballot [ nil, b, nil ]
  end

  test "cancelled drags and touches leave the ordering unchanged" do
    a, b, = sign_in_and_setup_voting(%w[Banana Cactus Dinosaur])
    open_voting_page
    keyboard_place(a, 1)
    assert_ballot [ a, nil, nil ]

    # Drag that ends without a drop (e.g. Escape or released outside).
    page.execute_script(<<~JS, a.id.to_s)
      const el = document.querySelector(`[data-answer-id='${arguments[0]}']`)
      const dt = new DataTransfer()
      el.dispatchEvent(new DragEvent("dragstart", { bubbles: true, dataTransfer: dt }))
      el.dispatchEvent(new DragEvent("dragend", { bubbles: true, dataTransfer: dt }))
    JS
    assert_ballot [ a, nil, nil ]

    # Touch that the browser cancels mid-move.
    page.execute_script(<<~JS, b.id.to_s)
      const el = document.querySelector(`[data-answer-id='${arguments[0]}']`)
      const handle = el.querySelector(".ranking-handle")
      const slot = document.querySelector("[data-rank='2']").getBoundingClientRect()
      const touch = (x, y) => new Touch({ identifier: 1, target: handle, clientX: x, clientY: y })
      const r = handle.getBoundingClientRect()
      handle.dispatchEvent(new TouchEvent("touchstart", { bubbles: true, cancelable: true, touches: [touch(r.x + 2, r.y + 2)] }))
      handle.dispatchEvent(new TouchEvent("touchmove", { bubbles: true, cancelable: true, touches: [touch(slot.x + 40, slot.y + slot.height / 2)] }))
      handle.dispatchEvent(new TouchEvent("touchcancel", { bubbles: true, cancelable: true, touches: [] }))
    JS
    assert_ballot [ a, nil, nil ]
    assert_equal "", page.evaluate_script("document.body.style.overflow")
    assert_no_selector ".touch-dragging", visible: :all
  end

  test "reconnecting the controller keeps the current ordering and does not double-handle input" do
    a, b, c = sign_in_and_setup_voting(%w[Banana Cactus Dinosaur])
    open_voting_page
    keyboard_place(b, 1)
    keyboard_place(a, 3)
    assert_ballot [ b, nil, a ]

    reconnect_controller
    assert_ballot [ b, nil, a ]

    # One Enter must select exactly once (duplicate listeners would toggle it off again).
    answer_el(c).send_keys(:enter)
    assert_selector "[data-answer-id='#{c.id}'].keyboard-selected"
    find("[data-rank='2']").send_keys(:enter)
    assert_ballot [ b, c, a ], state: "complete"

    # A single drop after reconnecting still swaps once.
    drag_to_slot(a, 1)
    assert_ballot [ a, c, b ]
  end

  test "a player with nothing to rank sees a distinct no-choice state" do
    sign_in_and_setup_voting([])
    visit game_prompt_voting_path(@game_prompt)

    assert_selector "[data-controller='ranked-voting'][data-ballot-state='no-choices']"
    assert_text "There are no other answers to rank this round."
    assert_no_button "Submit Rankings"
  end

  private

  def sign_in_and_setup_voting(texts)
    visit new_session_path
    fill_in "name", with: "MixedPlayer"
    fill_in "code", with: @room.code
    click_button "Join Game"

    @player = User.find_by!(name: "MixedPlayer", room: @room)
    game = Game.create!(room: @room, story: @story)
    @game_prompt = GamePrompt.create!(game: game, prompt: @prompt, blank: @blank, order: 0)
    game.update!(current_game_prompt: @game_prompt)
    @room.update!(current_game: game, status: RoomStatus::Voting)

    Answer.create!(game: game, game_prompt: @game_prompt, user: @player, text: "my answer")
    texts.each_with_index.map do |text, i|
      other = User.create!(name: "Other#{i}", room: @room)
      Answer.create!(game: game, game_prompt: @game_prompt, user: other, text: text)
    end
  end

  def open_voting_page
    visit game_prompt_voting_path(@game_prompt)
    wait_for_page_ready(controller: "ranked-voting")
    assert_selector ".ranking-answer[tabindex='0']"
  end

  def answer_el(answer)
    find("[data-answer-id='#{answer.id}']")
  end

  def keyboard_place(answer, rank)
    answer_el(answer).send_keys(:enter)
    assert_selector "[data-answer-id='#{answer.id}'].keyboard-selected"
    find("[data-rank='#{rank}']").send_keys(:enter)
    assert_selector "[data-rank='#{rank}'] [data-answer-id='#{answer.id}']"
  end

  def drag_to_slot(answer, rank)
    drag_to(answer, "[data-rank='#{rank}']")
  end

  def drag_to_list(answer)
    drag_to(answer, "[data-ranked-voting-target='answersContainer']")
  end

  def drag_to(answer, target_selector)
    page.execute_script(<<~JS, answer.id.to_s, target_selector)
      const el = document.querySelector(`[data-answer-id='${arguments[0]}']`)
      const target = document.querySelector(arguments[1])
      const dt = new DataTransfer()
      el.dispatchEvent(new DragEvent("dragstart", { bubbles: true, dataTransfer: dt }))
      target.dispatchEvent(new DragEvent("dragover", { bubbles: true, cancelable: true, dataTransfer: dt }))
      target.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer: dt }))
      el.dispatchEvent(new DragEvent("dragend", { bubbles: true, dataTransfer: dt }))
    JS
  end

  def touch_to_slot(answer, rank)
    page.execute_script(<<~JS, answer.id.to_s, rank.to_s)
      const el = document.querySelector(`[data-answer-id='${arguments[0]}']`)
      const slotEl = document.querySelector(`[data-rank='${arguments[1]}']`)
      slotEl.scrollIntoView({ block: "center" })
      el.scrollIntoView({ block: "nearest" })
      const handle = el.querySelector(".ranking-handle")
      const r = handle.getBoundingClientRect()
      const slot = slotEl.getBoundingClientRect()
      const touch = (x, y) => new Touch({ identifier: 1, target: handle, clientX: x, clientY: y })
      const end = touch(slot.x + slot.width / 2, slot.y + slot.height / 2)
      handle.dispatchEvent(new TouchEvent("touchstart", { bubbles: true, cancelable: true, touches: [touch(r.x + 2, r.y + 2)] }))
      handle.dispatchEvent(new TouchEvent("touchmove", { bubbles: true, cancelable: true, touches: [end] }))
      handle.dispatchEvent(new TouchEvent("touchend", { bubbles: true, cancelable: true, touches: [], changedTouches: [end] }))
    JS
  end

  def reconnect_controller
    page.execute_script(<<~JS)
      const el = document.querySelector("[data-controller='ranked-voting']")
      el.removeAttribute("data-controller")
      window.__rankedReconnect = new Promise(resolve => setTimeout(() => {
        el.setAttribute("data-controller", "ranked-voting")
        setTimeout(resolve, 50)
      }, 50))
    JS
    assert_selector "[data-controller='ranked-voting']"
  end

  # Asserts slots, hidden inputs, medals and the unranked list all agree.
  def assert_ballot(expected, state: nil)
    # Empty slots are "" because the driver drops nulls from returned arrays.
    expected_ids = expected.map { |answer| answer ? answer.id.to_s : "" }
    assert_selector "[data-controller='ranked-voting']#{state ? "[data-ballot-state='#{state}']" : ''}"

    expected.each_with_index do |answer, i|
      if answer
        assert_selector "[data-rank='#{i + 1}'] [data-answer-id='#{answer.id}']"
      else
        assert_no_selector "[data-rank='#{i + 1}'] .ranking-answer"
      end
    end

    snapshot = page.evaluate_script(<<~JS)
      (() => {
        const root = document.querySelector("[data-controller='ranked-voting']")
        const slots = [...root.querySelectorAll(".ranking-slot")]
        return {
          cards: slots.map(s => s.querySelector(".ranking-answer")?.dataset.answerId || ""),
          inputs: slots.map(s => s.querySelector("input[name^='rankings']").value),
          cardCounts: slots.map(s => s.querySelectorAll(".ranking-answer").length),
          listIds: [...root.querySelectorAll("[data-ranked-voting-target='answersContainer'] .ranking-answer")].map(a => a.dataset.answerId),
          listMedals: root.querySelectorAll("[data-ranked-voting-target='answersContainer'] .answer-medal").length,
          total: root.querySelectorAll(".ranking-answer").length
        }
      })()
    JS

    assert_equal expected_ids, snapshot["cards"], "visible cards"
    assert_equal expected_ids, snapshot["inputs"], "submitted rank inputs"
    assert snapshot["cardCounts"].all? { |n| n <= 1 }, "a slot holds more than one card"
    assert_equal 0, snapshot["listMedals"], "unranked answers should not show medals"
    ranked = expected_ids.reject(&:empty?)
    assert_empty ranked & snapshot["listIds"], "an answer is both ranked and unranked"
    assert_equal snapshot["total"], ranked.size + snapshot["listIds"].size
  end
end
