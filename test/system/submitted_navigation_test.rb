require "application_system_test_case"

class SubmittedNavigationTest < ApplicationSystemTestCase
  setup do
    @room = rooms(:one)
    @game = games(:one)
    @prompt = game_prompts(:one)
  end

  def join_as(name)
    visit new_session_path
    fill_in "name", with: name
    fill_in "code", with: @room.code
    click_button "Join Game"
    assert_text name
    User.find_by!(name: name, room: @room)
  end

  def start_round(status = RoomStatus::Answering)
    @game.update!(current_game_prompt: @prompt, next_game_phase_time: 3.minutes.from_now)
    @room.update!(current_game: @game, status: status)
  end

  # Drop and reopen the ActionCable socket, as after a network blip.
  def reconnect_cable
    page.execute_script(<<~JS)
      import("@hotwired/turbo-rails")
        .then(({ cable }) => cable.getConsumer())
        .then((consumer) => consumer.connection.reopen())
    JS
  end

  test "a player catches up after missing both voting and results broadcasts" do
    join_as("LastPlayer")
    start_round
    visit game_prompt_waiting_path(@prompt)
    assert_text "Answer submitted"

    # Change persisted phases without sending a Turbo Stream. Both should
    # recover before the five-second background polling interval.
    @room.update!(status: RoomStatus::Voting)
    assert_current_path game_prompt_voting_path(@prompt), wait: 3
    visit game_prompt_results_path(@prompt)
    assert_text "Counting Votes"
    @room.update!(status: RoomStatus::Results)
    assert_text "Round Complete!", wait: 3
  end

  test "a player who missed a broadcast while disconnected catches up on reconnect" do
    join_as("Reconnector")
    start_round
    visit game_prompt_path(@prompt)
    wait_for_turbo_cable_connection

    # Voting starts while the socket is down, so its broadcast never arrives.
    @room.update!(status: RoomStatus::Voting)
    sleep 0.5
    assert_current_path game_prompt_path(@prompt)

    reconnect_cable
    assert_current_path game_prompt_voting_path(@prompt), wait: 4
  end

  test "Counting Votes refreshes in place on the results broadcast and ignores stale ones" do
    join_as("Counter")
    start_round(RoomStatus::Voting)
    visit game_prompt_results_path(@prompt)
    assert_text "Counting Votes"
    wait_for_turbo_cable_connection
    voting_version = @room.reload.phase_version

    # A late copy of the voting broadcast must not pull the player backwards.
    @room.broadcast_phase_navigation(game_prompt_voting_path(@prompt), version: voting_version)
    sleep 1.5
    assert_current_path game_prompt_results_path(@prompt)
    assert_text "Counting Votes"

    # Results keep the same URL; the newer version still reloads the page.
    @room.update!(status: RoomStatus::Results)
    @room.broadcast_phase_navigation(game_prompt_results_path(@prompt))
    assert_text "Round Complete!", wait: 2
    assert_current_path game_prompt_results_path(@prompt)
  end

  test "a submitted screen is not rewound while the player's status catches up" do
    player = join_as("Laggard")
    start_round
    player.update!(status: UserStatus::Answering)

    visit game_prompt_waiting_path(@prompt)
    assert_text "Answer submitted"
    wait_for_turbo_cable_connection

    # Past the grace check: the queued answer job has not marked the player
    # as answered, but the room is still answering this prompt.
    sleep 1.8
    assert_current_path game_prompt_waiting_path(@prompt)
    assert_text "Answer submitted"

    @room.update!(status: RoomStatus::Voting)
    assert_current_path game_prompt_voting_path(@prompt), wait: 6
  end
end
