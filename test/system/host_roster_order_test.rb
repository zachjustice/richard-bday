require "application_system_test_case"

# The host roster moves finished players to the end of the list. The CSS
# animation only paces the move, so it must still happen when animations are
# disabled (reduced motion, background tabs, or `animation: none`).
class HostRosterOrderTest < ApplicationSystemTestCase
  setup do
    visit create_room_path
    click_button "Start a Game"
    assert_text "C'MON, GET IN HERE!"

    @room = Room.last
    game = games(:one)
    game.update!(room: @room, current_game_prompt: game_prompts(:one), next_game_phase_time: 3.minutes.from_now)
    users(:one).update!(room: @room, status: UserStatus::Answering)
    @players = %w[Ann Bo Cy].map do |name|
      User.create!(name: name, room: @room, status: UserStatus::Answering)
    end
    @room.update!(current_game: game, status: RoomStatus::Answering)
  end

  test "finished players move to the end and reopened players move back without animations" do
    visit room_status_path(@room)
    assert_selector "#users-with-status-list li", minimum: 3
    page.execute_script("const s = document.createElement('style'); s.textContent = '* { animation: none !important; transition: none !important; }'; document.head.appendChild(s)")

    ann, bo, _cy = @players
    assert_operator roster_names.index("Ann"), :<, roster_names.index("Cy")

    stream_roster_item(ann, completed: true, animate_move: true)
    assert_selector "#user_list_user_#{ann.id}[data-completed='true']"
    assert_equal "Ann", wait_for("Ann") { roster_names.last }, "a finished player should move to the end"
    assert_no_selector "#user_list_user_#{ann.id}.will-move-to-end"

    stream_roster_item(bo, completed: true, animate_move: true)
    assert_equal %w[Ann Bo], wait_for(%w[Ann Bo]) { roster_names.last(2) }

    # Ann reopens their answer: they go back ahead of everyone who is done.
    stream_roster_item(ann, completed: false)
    assert_selector "#user_list_user_#{ann.id}[data-completed='false']"
    names = roster_names
    assert_equal "Bo", names.last
    assert_operator names.index("Ann"), :<, names.index("Bo")
  end

  private

  def roster_names
    page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll("#users-with-status-list > li")).map(li => li.textContent.replace("✓", "").trim().split(" ").pop())
    JS
  end

  def stream_roster_item(user, completed:, animate_move: false)
    html = ApplicationController.render(
      partial: "rooms/partials/user_with_status_item",
      locals: { user: user, completed: completed, color: "blue", animate_move: animate_move }
    )
    stream = %(<turbo-stream action="replace" target="user_list_user_#{user.id}"><template>#{html}</template></turbo-stream>)
    page.execute_script("document.body.insertAdjacentHTML('beforeend', #{stream.to_json})")
  end

  # Polls the block until it returns `expected` or the timeout passes, then
  # returns the last value for the assertion message.
  def wait_for(expected, timeout: 3)
    deadline = Time.now + timeout
    loop do
      value = yield
      return value if value == expected || Time.now > deadline
      sleep 0.05
    end
  end
end
