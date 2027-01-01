require "test_helper"

# Regression coverage for room lifecycle transitions (issue #59): a rejected or
# failed transition must leave the room, its game and the current prompt as
# they were, and replay must land web rooms in the lobby and Discord rooms in
# story selection with no trace of the finished game.
class RoomLifecycleTransitionsTest < ActionDispatch::IntegrationTest
  setup do
    @story = stories(:one)
    suffix = SecureRandom.hex(4)

    @room = Room.create!(code: "lc#{suffix}", status: RoomStatus::WaitingRoom)
    @creator = User.create!(name: "Creator-lc#{suffix}", room: @room, role: User::CREATOR)
    @player = User.create!(name: "PlayerLC#{suffix}", room: @room, role: User::PLAYER)

    resume_session_as(@room.code, @creator.name)
  end

  #################################################
  # Rejected transitions leave the previous phase intact
  #################################################

  test "a direct start from WaitingRoom cannot skip story selection" do
    snapshot = room_snapshot

    assert_no_difference([ "Game.count", "GamePrompt.count" ]) do
      post start_room_path(@room), params: { story: @story.id, room: { voting_style: "ranked_top_3" } }
    end

    assert_redirected_to room_status_path(@room)
    assert_equal snapshot, room_snapshot
    assert_equal RoomStatus::WaitingRoom, @room.status
  end

  test "starting again mid-game is rejected without creating a game" do
    start_game
    snapshot = room_snapshot

    assert_no_difference([ "Game.count", "GamePrompt.count" ]) do
      post start_room_path(@room), params: { story: @story.id }
    end

    assert_redirected_to room_status_path(@room)
    assert_equal snapshot, room_snapshot
  end

  test "a failed start rolls back the game, its prompts and the voting style" do
    @room.update!(status: RoomStatus::StorySelection, voting_style: "vote_once")
    broken_story = Story.create!(title: "Broken", text: "x", original_text: "x", published: true)
    Blank.create!(story: broken_story, tags: "noun")
    Blank.create!(story: broken_story, tags: "tag-without-prompts")
    first_blank = broken_story.blanks.order(:id).first
    StoryPrompt.create!(story: broken_story, blank: first_blank, prompt: prompts(:one))

    assert_no_difference([ "Game.count", "GamePrompt.count" ]) do
      post start_room_path(@room), params: { story: broken_story.id, room: { voting_style: "ranked_top_3" } }
    end

    assert_redirected_to room_status_path(@room)
    assert_match(/Couldn't start game/, flash[:alert])
    @room.reload
    assert_equal RoomStatus::StorySelection, @room.status
    assert_nil @room.current_game_id
    assert_equal "vote_once", @room.voting_style

    # The lobby still works after the failure.
    post start_room_path(@room), params: { story: @story.id }
    assert_equal RoomStatus::Answering, @room.reload.status
  end

  test "a repeated next click advances exactly one round" do
    start_game
    @room.update!(status: RoomStatus::Results)

    post next_room_path(@room)
    @room.reload
    second_prompt_id = @room.current_game.current_game_prompt_id
    assert_equal 1, @room.current_game.current_game_prompt.order
    snapshot = room_snapshot

    post next_room_path(@room)

    assert_redirected_to room_status_path(@room)
    assert_equal snapshot, room_snapshot
    assert_equal second_prompt_id, @room.reload.current_game.current_game_prompt_id
  end

  test "next is rejected while players are still answering or voting" do
    start_game

    [ RoomStatus::Answering, RoomStatus::Voting ].each do |phase|
      @room.update!(status: phase)
      snapshot = room_snapshot

      post next_room_path(@room)

      assert_redirected_to room_status_path(@room)
      assert_equal snapshot, room_snapshot, "next changed the room during #{phase}"
    end
  end

  test "credits and story toggles are rejected outside the endgame" do
    start_game
    snapshot = room_snapshot

    post room_credits_path(@room)
    assert_equal snapshot, room_snapshot

    post room_final_results_path(@room)
    assert_equal snapshot, room_snapshot
  end

  test "credits are rejected when the room has no game" do
    @room.update!(status: RoomStatus::FinalResults)

    post room_credits_path(@room)

    assert_equal RoomStatus::FinalResults, @room.reload.status
  end

  test "start_new_game is rejected mid-round" do
    start_game
    snapshot = room_snapshot

    post start_new_room_game_path(@room)

    assert_redirected_to room_status_path(@room)
    assert_equal snapshot, room_snapshot
  end

  test "initialize_room is rejected mid-game" do
    start_game
    snapshot = room_snapshot

    post initialize_room_path(@room)

    assert_equal snapshot, room_snapshot
  end

  test "end_game is rejected when no game is running" do
    @room.update!(status: RoomStatus::StorySelection)

    post end_room_game_path(@room)

    assert_equal RoomStatus::StorySelection, @room.reload.status
  end

  test "a rejected player is sent to the room's current phase" do
    start_game
    resume_session_as(@room.code, @player.name)

    post start_new_room_game_path(@room)

    assert_redirected_to game_prompt_path(@room.reload.current_game.current_game_prompt)
  end

  #################################################
  # Replay
  #################################################

  test "web replay returns to the lobby and the next game starts fresh" do
    old_game = play_to_credits

    post start_new_room_game_path(@room)

    assert_redirected_to room_status_path(@room)
    @room.reload
    assert_equal RoomStatus::WaitingRoom, @room.status
    assert_nil @room.current_game_id
    assert_nil old_game.reload.current_game_prompt_id

    # A second click on "Start New Game" is rejected and leaves the lobby alone.
    post start_new_room_game_path(@room)
    assert_equal RoomStatus::WaitingRoom, @room.reload.status

    get room_status_path(@room)
    assert_response :success

    resume_session_as(@room.code, @player.name)
    get waiting_for_new_game_path(@room)
    assert_response :success
    get show_room_path
    assert_response :success

    resume_session_as(@room.code, @creator.name)
    post initialize_room_path(@room)
    assert_equal RoomStatus::StorySelection, @room.reload.status
    get room_status_path(@room)
    assert_response :success
    assert_select "form[action=?]", start_room_path(@room)

    post start_room_path(@room), params: { story: @story.id }
    assert_fresh_game_started(old_game)
  end

  test "Discord replay goes to story selection and the navigator can pick a story" do
    make_discord_room
    old_game = play_to_credits
    end_session

    post start_new_room_game_path(@room), headers: @discord_headers, as: :turbo_stream

    assert_response :success
    assert_select "turbo-stream[action='navigate'][target=?]", show_room_path
    @room.reload
    assert_equal RoomStatus::StorySelection, @room.status
    assert_nil @room.current_game_id
    assert_nil old_game.reload.current_game_prompt_id

    # Lobby page no longer bounces to the finished game.
    get show_room_path, headers: @discord_headers
    assert_response :success
    assert_equal "text/html", response.media_type

    # Re-entering selection from the lobby is allowed.
    post initialize_room_path(@room), headers: @discord_headers
    assert_equal RoomStatus::StorySelection, @room.reload.status

    get room_status_path(@room), headers: @discord_headers
    assert_response :success
    assert_select "form[action=?]", start_room_path(@room)

    post start_room_path(@room), params: { story: @story.id }, headers: @discord_headers, as: :turbo_stream
    assert_response :success
    assert_fresh_game_started(old_game)
    assert_select "turbo-stream[action='navigate'][target=?]",
      game_prompt_path(@room.current_game.current_game_prompt)
  end

  test "Discord replay from the host session also lands in story selection" do
    make_discord_room
    play_to_credits

    post start_new_room_game_path(@room)

    assert_redirected_to room_status_path(@room)
    @room.reload
    assert_equal RoomStatus::StorySelection, @room.status
    assert_nil @room.current_game_id
  end

  private

  def start_game
    post initialize_room_path(@room) if @room.reload.status == RoomStatus::WaitingRoom
    post start_room_path(@room), params: { story: @story.id }
    @room.reload
    assert_equal RoomStatus::Answering, @room.status
  end

  def play_to_credits
    start_game
    game = @room.current_game
    prompt_count = GamePrompt.where(game: game).count
    prompt_count.times do
      Answer.create!(text: "answer", user: @player, game: game,
        game_prompt: game.reload.current_game_prompt, won: true)
      @room.reload.update!(status: RoomStatus::Results)
      post next_room_path(@room)
    end
    assert_equal RoomStatus::FinalResults, @room.reload.status

    post room_credits_path(@room)
    assert_equal RoomStatus::Credits, @room.reload.status
    game
  end

  def make_discord_room
    suffix = SecureRandom.hex(4)
    @room.update!(is_discord_activity: true, discord_instance_id: "inst-#{suffix}", discord_channel_id: "ch-#{suffix}")
    @player.update!(role: User::NAVIGATOR, discord_id: "nav-#{suffix}", discord_username: "nav#{suffix}")
    @discord_headers = { "Authorization" => "Bearer #{DiscordActivityToken.create_for_user(@player).token}" }
  end

  def assert_fresh_game_started(old_game)
    @room.reload
    game = @room.current_game
    assert_equal RoomStatus::Answering, @room.status
    assert_not_equal old_game.id, game.id
    assert_equal game.id, game.current_game_prompt.game_id
    assert_equal 0, game.current_game_prompt.order
  end

  def room_snapshot
    @room.reload
    game = @room.current_game
    [ @room.status, @room.current_game_id, @room.voting_style, game&.current_game_prompt_id, Game.where(room: @room).count ]
  end
end
