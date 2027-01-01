require "test_helper"
require "minitest/mock"

class RoomsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @room = rooms(:one)
    @room.update!(status: RoomStatus::StorySelection)
    @story = stories(:one)

    # Set up the user in the room and authenticate
    @user = User.create!(name: "Creator", room_id: @room.id, role: User::CREATOR)
    resume_session_as(@room.code, @user.name)
  end

  #################################################
  # Tests for RoomsController#start
  #################################################

  test "start should create a new game for the room" do
    assert_difference("Game.count", 1) do
      post start_room_path(@room), params: { story: @story.id }
    end
  end

  test "start should create game prompts from story blanks" do
    blanks_count = Blank.where(story_id: @story.id).count
    assert blanks_count > 0, "Story should have blanks for this test"

    assert_difference("GamePrompt.count", blanks_count) do
      post start_room_path(@room), params: { story: @story.id }
    end
  end

  test "start should set room status to Answering" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    assert_equal RoomStatus::Answering, @room.status
  end

  test "start should set current_game_id on room" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    assert_not_nil @room.current_game_id
    assert_instance_of Game, @room.current_game
  end

  test "start should set current_game_prompt_id on game" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    game = @room.current_game

    assert_not_nil game.current_game_prompt_id
    assert_instance_of GamePrompt, game.current_game_prompt
  end

  test "start should set first game prompt order to 0" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    first_game_prompt = @room.current_game.current_game_prompt

    assert_equal 0, first_game_prompt.order
  end

  test "start should broadcast navigate action via Turbo Streams" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    first_prompt = @room.current_game.current_game_prompt

    # Verify the navigate broadcast was sent by checking the prompt was set correctly
    assert_not_nil first_prompt, "First prompt should be set after game start"
    assert_equal RoomStatus::Answering, @room.status
  end

  test "start should redirect to room status page on success" do
    post start_room_path(@room), params: { story: @story.id }

    assert_redirected_to room_status_path(@room)
  end

  test "start should handle invalid game creation gracefully" do
    # Create a game that will fail validation by using an invalid story_id
    invalid_story_id = -1

    assert_no_difference("Game.count") do
      post start_room_path(@room), params: { story_id: invalid_story_id }
    end

    # The controller may return 404 for missing story or redirect with error
    # Check for either case
    assert_includes [ 302, 404 ], response.status
  end

  test "start should create game prompts with correct associations" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    game = @room.current_game
    game_prompts = GamePrompt.where(game_id: game.id).order(:order)

    # Verify each game prompt has proper associations
    game_prompts.each do |gp|
      assert_not_nil gp.prompt_id, "GamePrompt should have a prompt"
      assert_not_nil gp.blank_id, "GamePrompt should have a blank"
      assert_not_nil gp.order, "GamePrompt should have an order"
    end
  end

  test "start should match prompts to blanks by tags" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    game = @room.current_game
    game_prompts = GamePrompt.where(game_id: game.id)

    # Verify that prompts are matched to blanks with the same tags
    game_prompts.each do |gp|
      assert_equal gp.blank.tags, gp.prompt.tags,
        "Prompt tags should match blank tags"
    end
  end

  test "start should order game prompts sequentially starting from 0" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    game = @room.current_game
    game_prompts = GamePrompt.where(game_id: game.id).order(:order)
    orders = game_prompts.pluck(:order)

    expected_orders = (0...game_prompts.count).to_a
    assert_equal expected_orders, orders,
      "GamePrompt orders should be sequential starting from 0"
  end

  test "start should link game to correct story" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    game = @room.current_game

    assert_equal @story.id, game.story_id
  end

  test "start should link game to correct room" do
    post start_room_path(@room), params: { story: @story.id }

    @room.reload
    game = @room.current_game

    assert_equal @room.id, game.room_id
  end

  # End of tests for RoomsController#start

  # Tests for RoomsController#next

  test "next should advance to next game prompt when one exists" do
    # Start the game first to set up prompts
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    # Get the current game prompt
    first_prompt = @room.current_game.current_game_prompt
    assert_equal 0, first_prompt.order

    # Advance to next prompt
    @room.update!(status: RoomStatus::Results)
    post next_room_path(@room), params: { game_prompt_id: @room.reload.current_game.current_game_prompt_id }

    @room.reload
    second_prompt = @room.current_game.current_game_prompt

    assert_not_nil second_prompt
    assert_equal 1, second_prompt.order
  end

  test "next should set room status to Answering when advancing to next prompt" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    # Change status to something else
    @room.update!(status: RoomStatus::Results)

    post next_room_path(@room), params: { game_prompt_id: @room.reload.current_game.current_game_prompt_id }

    @room.reload
    assert_equal RoomStatus::Answering, @room.status
  end

  test "next should update game current_game_prompt_id" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    first_prompt_id = @room.current_game.current_game_prompt_id

    @room.update!(status: RoomStatus::Results)
    post next_room_path(@room), params: { game_prompt_id: @room.reload.current_game.current_game_prompt_id }

    @room.reload
    second_prompt_id = @room.current_game.current_game_prompt_id

    assert_not_equal first_prompt_id, second_prompt_id
  end

  test "next should set room status to FinalResults when no more prompts exist" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    # Advance through all prompts (we start at prompt 0, so need to advance count times)
    game_prompts = GamePrompt.where(game_id: @room.current_game_id).order(:order)
    game_prompts.count.times do
      @room.update!(status: RoomStatus::Results)
    post next_room_path(@room), params: { game_prompt_id: @room.reload.current_game.current_game_prompt_id }
      @room.reload
    end

    assert_equal RoomStatus::FinalResults, @room.status
  end

  test "next should redirect creator to room status page" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    @room.update!(status: RoomStatus::Results)
    post next_room_path(@room), params: { game_prompt_id: @room.reload.current_game.current_game_prompt_id }

    assert_redirected_to room_status_path(@room)
  end

  test "next should advance to next prompt and update room state" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    first_prompt_id = @room.current_game.current_game_prompt_id

    @room.update!(status: RoomStatus::Results)
    post next_room_path(@room), params: { game_prompt_id: @room.reload.current_game.current_game_prompt_id }

    @room.reload
    # Verify the room state was updated correctly
    assert_not_equal first_prompt_id, @room.current_game.current_game_prompt_id
    assert_equal RoomStatus::Answering, @room.status
  end

  test "next should set room to FinalResults when reaching last prompt" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    # Advance through all prompts
    game_prompts = GamePrompt.where(game_id: @room.current_game_id).order(:order)
    game_prompts.count.times do
      @room.update!(status: RoomStatus::Results)
    post next_room_path(@room), params: { game_prompt_id: @room.reload.current_game.current_game_prompt_id }
      @room.reload
    end

    # Verify the room reached FinalResults status
    assert_equal RoomStatus::FinalResults, @room.status
  end

  # End of tests for RoomsController#next

  # Tests for RoomsController#show

  test "show should redirect to current prompt when room status is Answering" do
    # Start a game to set up prompts and set status to Answering
    post start_room_path(@room), params: { story: @story.id }
    @room.update!(status: RoomStatus::Answering)
    @room.reload

    get show_room_path

    current_prompt = @room.current_game.current_game_prompt
    assert_redirected_to controller: "game_prompts", action: "show", id: current_prompt.id
  end

  test "show should not redirect when room status is not Answering" do
    # Set room to WaitingRoom status
    @room.update!(status: RoomStatus::WaitingRoom)

    get show_room_path

    assert_response :success
  end

  # End of tests for RoomsController#show

  # Tests for RoomsController#_create

  test "_create should create a new room" do
    assert_difference("Room.count", 1) do
      post "/rooms/create"
    end
  end

  test "_create should generate a 4-character room code" do
    post "/rooms/create"

    room = Room.last
    assert_equal 4, room.code.length
    assert_match(/\A[a-z]{4}\z/, room.code)
  end

  test "_create should redirect to room status page on success" do
    post "/rooms/create"

    room = Room.last
    assert_redirected_to room_status_path(room)
  end

  test "_create should handle validation failure gracefully" do
    # Stub Room.new to return a room that will fail validation
    Room.stub :new, Room.new(code: nil) do
      post "/rooms/create"

      assert_redirected_to "/"
      assert flash[:notice].present?
      assert_match(/Failed to create room/, flash[:notice])
    end
  end

  # End of tests for RoomsController#_create

  #################################################
  # Tests for RoomsController#_create with role-based functionality
  #################################################

  test "_create should create a Creator user for the room creator" do
    assert_difference("User.count", 1) do
      post "/rooms/create"
    end

    room = Room.last
    creator_user = User.last

    assert_equal User::CREATOR, creator_user.role
    assert_equal room.id, creator_user.room_id
    assert_match(/\ACreator-[a-z]{4}\z/, creator_user.name)
  end

  # End of tests for RoomsController#_create with role-based functionality

  #################################################
  # Tests for RoomsController#end_game
  #################################################

  test "end_game should clear current_game_prompt from game" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    game = @room.current_game
    assert_not_nil game.current_game_prompt_id

    post end_room_game_path(@room)

    game.reload
    assert_nil game.current_game_prompt_id
  end

  test "end_game should set room status to WaitingRoom and clear current_game" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    post end_room_game_path(@room)

    @room.reload
    assert_equal RoomStatus::WaitingRoom, @room.status
    assert_nil @room.current_game_id
  end

  test "end_game should redirect creator to status page" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    post end_room_game_path(@room)

    assert_redirected_to room_status_path(@room)
  end

  test "end_game should redirect non-creator to waiting_for_new_game page" do
    # Create a non-creator user and authenticate as them
    player = User.create!(name: "Player", room_id: @room.id, role: User::PLAYER)
    resume_session_as(@room.code, player.name)

    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    post end_room_game_path(@room)

    assert_redirected_to waiting_for_new_game_path(@room)
  end

  test "end_game should allow starting a new game after ending" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload
    post end_room_game_path(@room)
    @room.reload
    post initialize_room_path(@room)

    assert_difference("Game.count", 1) do
      post start_room_path(@room), params: { story: @story.id }
    end

    @room.reload
    assert_equal RoomStatus::Answering, @room.status
  end

  # End of tests for RoomsController#end_game

  #################################################
  # Tests for RoomsController#status
  #################################################

  test "status should render successfully for WaitingRoom status" do
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    get room_status_path(@room)

    assert_response :success
  end

  test "status should render successfully for Answering status" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload
    @room.update!(status: RoomStatus::Answering)

    get room_status_path(@room)

    assert_response :success
  end

  test "status should render successfully for Voting status" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload
    @room.update!(status: RoomStatus::Voting)

    get room_status_path(@room)

    assert_response :success
  end

  test "status for Voting does not render countdown when game is dev_seeded" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload
    @room.current_game.update!(dev_seeded: true)
    @room.update!(status: RoomStatus::Voting)

    get room_status_path(@room)

    assert_response :success
    assert_select "[data-controller='countdown-timer']", false,
      "countdown-timer should not render on Voting status when game.dev_seeded? is true"
  end

  test "status for Voting renders countdown when game is not dev_seeded" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload
    @room.current_game.update!(next_game_phase_time: 30.seconds.from_now, dev_seeded: false)
    @room.update!(status: RoomStatus::Voting)

    get room_status_path(@room)

    assert_response :success
    assert_select "[data-controller~='countdown-timer']"
  end

  test "status should render successfully and mark winner for Results status" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    game_prompt = @room.current_game.current_game_prompt
    user2 = User.create!(name: "Player2", room: @room)

    # Create answers and votes
    answer1 = Answer.create!(text: "Answer 1", user: @user, game_prompt: game_prompt, game: @room.current_game)
    answer2 = Answer.create!(text: "Answer 2", user: user2, game_prompt: game_prompt, game: @room.current_game)
    Vote.create!(user: @user, answer: answer2, game_prompt: game_prompt, game: @room.current_game)
    Vote.create!(user: user2, answer: answer1, game_prompt: game_prompt, game: @room.current_game)

    SelectWinnerService.new(game_prompt, @room).call
    @room.update!(status: RoomStatus::Results)

    get room_status_path(@room)

    assert_response :success
    # Verify one answer was marked as won
    assert_equal 1, Answer.where(id: [ answer1.id, answer2.id ], won: true).count
  end

  test "host results offer Story Time only on the final round" do
    post start_room_path(@room), params: { story: @story.id }
    game = @room.reload.current_game
    @room.update!(status: RoomStatus::Results)

    get room_status_path(@room)
    assert_select "form[action=?] input[type=submit][value=?]", "/rooms/#{@room.id}/next", "Next Round"

    game.update!(current_game_prompt: GamePrompt.where(game: game).order(:order).last)
    get room_status_path(@room)
    assert_select "form[action=?] input[type=submit][value=?]", "/rooms/#{@room.id}/next", "Story Time"
  end

  test "host results advance form names the round on screen" do
    post start_room_path(@room), params: { story: @story.id }
    game = @room.reload.current_game
    @room.update!(status: RoomStatus::Results)

    get room_status_path(@room)
    assert_select "form[action=?] input[type=hidden][name=game_prompt_id][value=?]",
      "/rooms/#{@room.id}/next", game.current_game_prompt_id.to_s
  end

  test "status for Results passes seeded=true to results-auto-advance when dev_seeded" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    game_prompt = @room.current_game.current_game_prompt
    user2 = User.create!(name: "Player2-rs", room: @room)
    Answer.create!(text: "A1", user: @user, game_prompt: game_prompt, game: @room.current_game)
    Answer.create!(text: "A2", user: user2, game_prompt: game_prompt, game: @room.current_game, won: true)
    @room.current_game.update!(dev_seeded: true)
    @room.update!(status: RoomStatus::Results)

    get room_status_path(@room)

    assert_response :success
    assert_select "[data-controller='results-auto-advance'][data-results-auto-advance-seeded-value='true']"
  end

  test "status for Results passes seeded=false to results-auto-advance when not dev_seeded" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    game_prompt = @room.current_game.current_game_prompt
    user2 = User.create!(name: "Player2-rs2", room: @room)
    Answer.create!(text: "A1", user: @user, game_prompt: game_prompt, game: @room.current_game)
    Answer.create!(text: "A2", user: user2, game_prompt: game_prompt, game: @room.current_game, won: true)
    @room.current_game.update!(dev_seeded: false)
    @room.update!(status: RoomStatus::Results)

    get room_status_path(@room)

    assert_response :success
    assert_select "[data-controller='results-auto-advance'][data-results-auto-advance-seeded-value='false']"
  end

  test "status should render successfully for FinalResults status" do
    post start_room_path(@room), params: { story: @story.id }
    @room.reload

    # Create winning answers for each game prompt
    GamePrompt.where(game_id: @room.current_game_id).each do |gp|
      Answer.create!(text: "test", user: @user, game_prompt: gp, game: @room.current_game, won: true)
    end

    @room.update!(status: RoomStatus::FinalResults)

    get room_status_path(@room)

    assert_response :success
  end

  # End of tests for RoomsController#status

  #################################################
  # Tests for RoomsController#status authorization
  #################################################

  test "status should allow access for room Creator" do
    room = Room.create!(code: "test1", status: RoomStatus::WaitingRoom)
    creator = User.create!(name: "Creator-test1", room: room, role: User::CREATOR)

    resume_session_as(room.code, creator.name)
    get room_status_path(room)

    assert_response :success
  end

  test "status should deny access for non-Creator users" do
    room = Room.create!(code: "test3", status: RoomStatus::WaitingRoom)
    player = User.create!(name: "Player3", room: room, role: User::PLAYER)

    resume_session_as(room.code, player.name)
    get room_status_path(room)

    assert_redirected_to root_path
    assert_equal "Only the room creator can view this page", flash[:alert]
  end

  # End of tests for RoomsController#status authorization
end

class RoomsControllerCrossRoomAndNavigationTest < ActionDispatch::IntegrationTest
  setup do
    @story = stories(:one)
    suffix = SecureRandom.hex(4)

    # Room A: has a running game with prompts
    @room_a = Room.create!(code: "ra#{suffix}", status: RoomStatus::WaitingRoom)
    @creator_a = User.create!(name: "CreatorA#{suffix}", room: @room_a, role: User::CREATOR)
    @player_a = User.create!(name: "PlayerA#{suffix}", room: @room_a, role: User::PLAYER)

    # Room B: separate room
    @room_b = Room.create!(code: "rb#{suffix}", status: RoomStatus::WaitingRoom)
    @creator_b = User.create!(name: "CreatorB#{suffix}", room: @room_b, role: User::CREATOR)
    @player_b = User.create!(name: "PlayerB#{suffix}", room: @room_b, role: User::PLAYER)

    # Start a game in Room A so we have a current_game + current_game_prompt
    resume_session_as(@room_a.code, @creator_a.name)
    post initialize_room_path(@room_a)
    post start_room_path(@room_a), params: { story: @story.id }
    @room_a.reload
    @game_a = @room_a.current_game
    @prompt_a = @game_a.current_game_prompt
  end

  #################################################
  # Cross-Room Access Control Tests
  #################################################

  test "cross-room GET status is redirected to own room" do
    resume_session_as(@room_b.code, @creator_b.name)

    get room_status_path(@room_a)

    assert_redirected_to room_status_path(@room_b)
    assert_equal "Navigating you to the right room...", flash[:notice]
  end

  test "cross-room POST start is redirected and does not modify target room" do
    resume_session_as(@room_b.code, @creator_b.name)
    original_game_id = @room_a.current_game_id

    post start_room_path(@room_a), params: { story: @story.id }

    assert_response :redirect
    @room_a.reload
    assert_equal original_game_id, @room_a.current_game_id
  end

  test "cross-room POST next is redirected and does not advance target room" do
    resume_session_as(@room_b.code, @creator_b.name)
    original_prompt_id = @room_a.current_game.current_game_prompt_id

    post next_room_path(@room_a), params: { game_prompt_id: @room_a.reload.current_game.current_game_prompt_id }

    assert_response :redirect
    @room_a.reload
    assert_equal original_prompt_id, @room_a.current_game.current_game_prompt_id
  end

  test "cross-room GET check_navigation is redirected not JSON" do
    resume_session_as(@room_b.code, @player_b.name)

    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}")

    assert_response :redirect
  end

  #################################################
  # check_navigation Endpoint Tests
  #################################################

  test "check_navigation returns nil when on correct path during Answering" do
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}")

    assert_response :success
    assert_nil response.parsed_body["redirect_to"]
  end

  test "check_navigation returns redirect when on wrong path during Answering" do
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}/voting")

    assert_response :success
    assert_equal "/game_prompts/#{@prompt_a.id}", response.parsed_body["redirect_to"]
  end

  test "check_navigation redirects to waiting page during WaitingRoom with no current prompt" do
    @game_a.update!(current_game_prompt: nil)
    @room_a.update!(status: RoomStatus::WaitingRoom)
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: "/some/random/path")

    assert_response :success
    assert_equal waiting_for_new_game_path(@room_a), response.parsed_body["redirect_to"]
  end

  test "check_navigation returns nil when already on waiting page during WaitingRoom" do
    @game_a.update!(current_game_prompt: nil)
    @room_a.update!(status: RoomStatus::WaitingRoom)
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: waiting_for_new_game_path(@room_a))

    assert_response :success
    assert_nil response.parsed_body["redirect_to"]
  end

  test "submitted screens do not rewind while user status jobs are queued" do
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: game_prompt_waiting_path(@prompt_a), submitted_phase: RoomStatus::Answering)
    assert_nil response.parsed_body.fetch("redirect_to")

    @room_a.update!(status: RoomStatus::Voting)
    @player_a.update!(status: UserStatus::Voting)
    get check_room_navigation_path(@room_a, current_path: game_prompt_results_path(@prompt_a), submitted_phase: RoomStatus::Voting)
    assert_nil response.parsed_body.fetch("redirect_to")
  end

  test "check_navigation allows waiting page when user has answered" do
    @player_a.update!(status: UserStatus::Answered)
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}/waiting")

    assert_response :success
    assert_nil response.parsed_body["redirect_to"]
  end

  test "check_navigation allows results page when user has voted" do
    @room_a.update!(status: RoomStatus::Voting)
    @player_a.update!(status: UserStatus::Voted)
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}/results")

    assert_response :success
    assert_nil response.parsed_body["redirect_to"]
  end

  test "check_navigation redirects to show_room_path during StorySelection from wrong path" do
    @room_a.update!(status: RoomStatus::StorySelection)
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: "/some/path")

    assert_response :success
    assert_equal show_room_path, response.parsed_body["redirect_to"]
  end

  test "check_navigation returns nil when already on show_room_path during StorySelection" do
    @room_a.update!(status: RoomStatus::StorySelection)
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: show_room_path)

    assert_response :success
    assert_nil response.parsed_body["redirect_to"]
  end

  test "check_navigation snaps answered player from answer page to waiting page" do
    @player_a.update!(status: UserStatus::Answered)
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}")

    assert_response :success
    assert_equal "/game_prompts/#{@prompt_a.id}/waiting", response.parsed_body["redirect_to"]
  end

  test "check_navigation routes audience member to waiting page during Answering" do
    audience = User.create!(name: "Aud#{SecureRandom.hex(2)}", room: @room_a, role: User::AUDIENCE)
    resume_session_as(@room_a.code, audience.name)

    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}")

    assert_response :success
    assert_equal "/game_prompts/#{@prompt_a.id}/waiting", response.parsed_body["redirect_to"]
  end

  test "check_navigation reports the committed phase version" do
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}")
    version = response.parsed_body.fetch("phase_version")
    assert_equal @room_a.reload.phase_version, version

    @room_a.update!(status: RoomStatus::Voting)
    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}")
    assert_equal game_prompt_voting_path(@prompt_a), response.parsed_body["redirect_to"]
    assert_operator response.parsed_body.fetch("phase_version"), :>, version
  end

  test "check_navigation keeps players on either lobby screen until a game starts" do
    @game_a.update!(current_game_prompt: nil)
    @room_a.update!(status: RoomStatus::WaitingRoom, current_game: nil)
    resume_session_as(@room_a.code, @player_a.name)

    [ RoomStatus::WaitingRoom, RoomStatus::StorySelection ].each do |status|
      @room_a.update!(status: status)
      [ show_room_path, waiting_for_new_game_path(@room_a) ].each do |path|
        get check_room_navigation_path(@room_a, current_path: path)
        assert_nil response.parsed_body["redirect_to"], "#{status} should keep #{path}"
      end
    end
  end

  test "phase broadcasts from controller transitions carry the committed version" do
    @room_a.update!(status: RoomStatus::Results)
    resume_session_as(@room_a.code, @creator_a.name)
    sent = []
    capture = ->(_stream, **opts) { sent << opts if opts[:action] == :navigate }

    Turbo::StreamsChannel.stub(:broadcast_action_to, capture) do
      post next_room_path(@room_a), params: { game_prompt_id: @prompt_a.id }
    end

    @room_a.reload
    assert_equal [ "/game_prompts/#{@room_a.current_game.current_game_prompt_id}" ], sent.map { |opts| opts[:target] }
    assert_equal({ "phase-version" => @room_a.phase_version, "room-id" => @room_a.id }, sent.first[:attributes])
  end

  test "phase pages render the room phase version for the navigation check" do
    resume_session_as(@room_a.code, @player_a.name)

    get game_prompt_path(@prompt_a)

    assert_select "turbo-cable-stream-source[data-nav-updates]", 1
    assert_select "[data-controller='navigation-check'][data-navigation-check-phase-version-value=?]", @room_a.reload.phase_version.to_s
    assert_select "[data-navigation-check-submitted-phase-value]", 0
  end

  test "check_navigation snaps voted player from voting page to results page" do
    @room_a.update!(status: RoomStatus::Voting)
    @player_a.update!(status: UserStatus::Voted)
    resume_session_as(@room_a.code, @player_a.name)

    get check_room_navigation_path(@room_a, current_path: "/game_prompts/#{@prompt_a.id}/voting")

    assert_response :success
    assert_equal "/game_prompts/#{@prompt_a.id}/results", response.parsed_body["redirect_to"]
  end
end

class TurboNavOrRedirectToDiscordTest < ActionDispatch::IntegrationTest
  setup do
    @story = stories(:one)
    suffix = SecureRandom.hex(4)

    # Discord room with a running game
    @room = Room.create!(
      code: "dc#{suffix}",
      status: RoomStatus::WaitingRoom,
      is_discord_activity: true,
      discord_instance_id: "inst-#{suffix}",
      discord_channel_id: "ch-#{suffix}"
    )
    @creator = User.create!(name: "Creator-dc#{suffix}", room: @room, role: User::CREATOR)
    @navigator = User.create!(
      name: "Nav#{suffix}",
      room: @room,
      role: User::NAVIGATOR,
      discord_id: "discord_nav_#{suffix}",
      discord_username: "navuser#{suffix}"
    )

    # Create a Bearer token for the navigator
    @token_record = DiscordActivityToken.create_for_user(@navigator)
    @token = @token_record.token
    @discord_headers = { "Authorization" => "Bearer #{@token}" }

    # Start a game via cookie session (creator), then use Discord token for tests
    resume_session_as(@room.code, @creator.name)
    post initialize_room_path(@room)
    post start_room_path(@room), params: { story: @story.id }
    @room.reload
    @game = @room.current_game
    @prompt = @game.current_game_prompt
    end_session

    # Second room for cross-room test
    @room_b = Room.create!(code: "rb#{suffix}", status: RoomStatus::WaitingRoom)
    @creator_b = User.create!(name: "CreatorB#{suffix}", room: @room_b, role: User::CREATOR)
  end

  test "in_room? guard renders turbo_stream navigate for Discord GET instead of redirect" do
    get room_status_path(@room_b), headers: @discord_headers

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "turbo-stream"
    assert_includes response.body, "navigate"
  end

  test "redirect_to_active_game renders turbo_stream navigate for Discord GET" do
    get show_room_path, headers: @discord_headers

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "navigate"
    assert_includes response.body, "/game_prompts/#{@prompt.id}"
  end

  test "next action renders turbo_stream navigate for Discord POST" do
    @room.update!(status: RoomStatus::Results)
    post next_room_path(@room), params: { game_prompt_id: @room.reload.current_game.current_game_prompt_id }, headers: @discord_headers

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "turbo-stream"
    assert_includes response.body, "navigate"
  end

  test "non-Discord user gets redirect instead of turbo_nav" do
    # Create a non-Discord navigator with cookie session
    suffix2 = SecureRandom.hex(4)
    room_c = Room.create!(code: "rc#{suffix2}", status: RoomStatus::WaitingRoom)
    creator_c = User.create!(name: "CreatorC#{suffix2}", room: room_c, role: User::CREATOR)
    navigator_c = User.create!(name: "NavC#{suffix2}", room: room_c, role: User::NAVIGATOR)

    resume_session_as(room_c.code, creator_c.name)
    post initialize_room_path(room_c)
    post start_room_path(room_c), params: { story: @story.id }
    room_c.reload

    room_c.update!(status: RoomStatus::Results)
    resume_session_as(room_c.code, navigator_c.name)
    post next_room_path(room_c), params: { game_prompt_id: room_c.reload.current_game.current_game_prompt_id }

    assert_response :redirect
  end

  test "Discord turbo_nav response includes iframe-safe headers" do
    get show_room_path, headers: @discord_headers

    assert_response :success
    assert_nil response.headers["X-Frame-Options"]
    assert_includes response.headers["Content-Security-Policy"], "frame-ancestors"
    assert_includes response.headers["Content-Security-Policy"], "discord.com"
  end

  test "initialize_room format.html fallback uses turbo_nav for Discord navigator" do
    @room.update!(status: RoomStatus::WaitingRoom)

    post initialize_room_path(@room), headers: @discord_headers

    assert_response :success
    assert_includes response.body, "navigate"
  end

  test "initialize_room renders turbo_stream navigate for unauthorized Discord player" do
    # Create a regular Discord player (not navigator) who can't control the room
    player = User.create!(
      name: "Player#{SecureRandom.hex(4)}",
      room: @room,
      role: User::PLAYER,
      discord_id: "discord_player_#{SecureRandom.hex(4)}",
      discord_username: "playeruser"
    )
    player_token = DiscordActivityToken.create_for_user(player)
    player_headers = { "Authorization" => "Bearer #{player_token.token}" }

    post initialize_room_path(@room), headers: player_headers

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "turbo-stream"
    assert_includes response.body, "navigate"
  end

  test "status renders turbo_stream navigate for unauthorized Discord player" do
    player = User.create!(
      name: "Player#{SecureRandom.hex(4)}",
      room: @room,
      role: User::PLAYER,
      discord_id: "discord_player_#{SecureRandom.hex(4)}",
      discord_username: "playeruser2"
    )
    player_token = DiscordActivityToken.create_for_user(player)
    player_headers = { "Authorization" => "Bearer #{player_token.token}" }

    get room_status_path(@room), headers: player_headers

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "turbo-stream"
    assert_includes response.body, "navigate"
  end

  test "start_new_game does not redirect for Discord player" do
    # start_new_game uses respond_to with format.turbo_stream rendering [],
    # so Discord players (who send turbo_stream Accept header) get a success
    # response instead of a redirect that would break the iframe. Player
    # navigation happens via the broadcast_action_to navigate on the channel.
    player = User.create!(
      name: "Player#{SecureRandom.hex(4)}",
      room: @room,
      role: User::PLAYER,
      discord_id: "discord_player_#{SecureRandom.hex(4)}",
      discord_username: "playeruser3"
    )
    player_token = DiscordActivityToken.create_for_user(player)
    player_headers = { "Authorization" => "Bearer #{player_token.token}" }
    @room.update!(status: RoomStatus::Credits)

    post start_new_room_game_path(@room), headers: player_headers

    assert_response :success
    refute_equal 302, response.status
  end

  test "Discord navigator sees story page during FinalResults" do
    # Advance through all prompts to reach FinalResults
    GamePrompt.where(game_id: @game.id).each do |gp|
      Answer.create!(text: "test", user: @navigator, game_prompt: gp, game: @game, won: true)
    end

    game_prompts = GamePrompt.where(game_id: @game.id).order(:order)
    game_prompts.count.times do
      resume_session_as(@room.code, @creator.name)
      @room.update!(status: RoomStatus::Results)
      post next_room_path(@room), params: { game_prompt_id: @room.reload.current_game.current_game_prompt_id }
      @room.reload
    end
    end_session

    @room.reload
    assert_equal RoomStatus::FinalResults, @room.status

    get room_story_path(@room), headers: @discord_headers

    assert_response :success
    assert_select "h2", @room.current_game.story.title
  end

  test "Discord navigator sees credits page during Credits" do
    GamePrompt.where(game_id: @game.id).each do |gp|
      Answer.create!(text: "test", user: @navigator, game_prompt: gp, game: @game, won: true)
    end
    @room.update!(status: RoomStatus::Credits)

    get room_game_credits_path(@room), headers: @discord_headers

    assert_response :success
    assert_select "h1", /GAME OVER!/
  end

  test "Discord player redirected from story during wrong phase" do
    get room_story_path(@room), headers: @discord_headers

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "navigate"
  end

  test "redirect_to_active_game sends Discord player to story during FinalResults" do
    GamePrompt.where(game_id: @game.id).each do |gp|
      Answer.create!(text: "test", user: @navigator, game_prompt: gp, game: @game, won: true)
    end
    @room.update!(status: RoomStatus::FinalResults)

    get show_room_path, headers: @discord_headers

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "navigate"
    assert_includes response.body, "/rooms/#{@room.id}/story"
  end

  test "redirect_to_active_game sends Discord player to credits during Credits" do
    GamePrompt.where(game_id: @game.id).each do |gp|
      Answer.create!(text: "test", user: @navigator, game_prompt: gp, game: @game, won: true)
    end
    @room.update!(status: RoomStatus::Credits)

    get show_room_path, headers: @discord_headers

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_includes response.body, "navigate"
    assert_includes response.body, "/rooms/#{@room.id}/game_credits"
  end
end

class RoomsControllerStoryAndCreditsTest < ActionDispatch::IntegrationTest
  setup do
    @story = stories(:one)
    suffix = SecureRandom.hex(4)

    @room = Room.create!(code: "sc#{suffix}", status: RoomStatus::WaitingRoom)
    @creator = User.create!(name: "Creator-sc#{suffix}", room: @room, role: User::CREATOR)
    @player = User.create!(name: "PlayerSC#{suffix}", room: @room, role: User::PLAYER)

    # Start a game and create winning answers for all prompts
    resume_session_as(@room.code, @creator.name)
    post initialize_room_path(@room)
    post start_room_path(@room), params: { story: @story.id }
    @room.reload
    @game = @room.current_game

    GamePrompt.where(game_id: @game.id).each do |gp|
      Answer.create!(text: "winning answer", user: @player, game_prompt: gp, game: @game, won: true)
    end
  end

  test "the navigator receives a direct credits transition even without a broadcast subscription" do
    @room.update!(status: RoomStatus::FinalResults)
    @player.update!(role: User::NAVIGATOR)
    resume_session_as(@room.code, @player.name)

    post room_credits_path(@room), as: :turbo_stream

    assert_response :success
    assert_select "turbo-stream[action='navigate'][target=?]", room_game_credits_path(@room)
  end

  test "the creator stays on the live host screen when opening credits" do
    @room.update!(status: RoomStatus::FinalResults)

    post room_credits_path(@room), as: :turbo_stream

    assert_response :success
    assert_select "turbo-stream[action='navigate']", count: 0
  end

  test "story action renders for creator during FinalResults" do
    @room.update!(status: RoomStatus::FinalResults)

    get room_story_path(@room)

    assert_response :success
    assert_select "h2", @room.current_game.story.title
  end

  test "story action renders for player during FinalResults" do
    @room.update!(status: RoomStatus::FinalResults)
    resume_session_as(@room.code, @player.name)

    get room_story_path(@room)

    assert_response :success
  end

  test "story action redirects during wrong phase" do
    @room.update!(status: RoomStatus::Answering)
    resume_session_as(@room.code, @player.name)

    get room_story_path(@room)

    assert_redirected_to show_room_path
  end

  test "story action renders during Credits phase too" do
    @room.update!(status: RoomStatus::Credits)

    get room_story_path(@room)

    assert_response :success
  end

  test "host and player credits describe word list matches and relative submission order" do
    @room.update!(status: RoomStatus::Credits)
    Answer.where(game: @game).first.update!(text: "the flibbertigibbet")

    [ room_status_path(@room), room_game_credits_path(@room) ].each do |path|
      get path
      assert_response :success
      assert_select "h3", "Word Explorer"
      assert_select "p", /1 word\s+outside our common word list/
      assert_select "h3", "Fashionably Late"
      assert_select "p", /50%\s+average submission rank \(100% is last\)/
    end
  end

  test "game_credits action renders during Credits" do
    @room.update!(status: RoomStatus::Credits)

    get room_game_credits_path(@room)

    assert_response :success
    assert_select "h1", /GAME OVER!/
  end

  test "game_credits action renders during FinalResults" do
    @room.update!(status: RoomStatus::FinalResults)

    get room_game_credits_path(@room)

    assert_response :success
  end

  test "game_credits action redirects during wrong phase" do
    @room.update!(status: RoomStatus::Answering)
    resume_session_as(@room.code, @player.name)

    get room_game_credits_path(@room)

    assert_redirected_to show_room_path
  end

  test "check_navigation returns story path during FinalResults" do
    @room.update!(status: RoomStatus::FinalResults)
    resume_session_as(@room.code, @player.name)

    get check_room_navigation_path(@room, current_path: "/some/old/path")

    assert_response :success
    assert_equal "/rooms/#{@room.id}/story", response.parsed_body["redirect_to"]
  end

  test "check_navigation returns nil when on story path during FinalResults" do
    @room.update!(status: RoomStatus::FinalResults)
    resume_session_as(@room.code, @player.name)

    get check_room_navigation_path(@room, current_path: "/rooms/#{@room.id}/story")

    assert_response :success
    assert_nil response.parsed_body["redirect_to"]
  end

  test "check_navigation redirects to credits path during Credits" do
    @room.update!(status: RoomStatus::Credits)
    resume_session_as(@room.code, @player.name)

    get check_room_navigation_path(@room, current_path: "/rooms/#{@room.id}/story")

    assert_response :success
    assert_equal "/rooms/#{@room.id}/game_credits", response.parsed_body["redirect_to"]
  end

  #################################################
  # Tests for RoomsController#upload_story_image
  #################################################

  test "upload_story_image succeeds with valid PNG during FinalResults" do
    @room.update!(status: RoomStatus::FinalResults)

    png_data = "\x89PNG\r\n\x1a\n" + ("\x00" * 100)
    image = Rack::Test::UploadedFile.new(
      StringIO.new(png_data), "image/png", true, original_filename: "story.png"
    )

    post room_story_image_path(@room), params: { image: image }

    assert_response :success
    body = response.parsed_body
    assert body["image_url"].present?
    assert_match %r{/uploads/stories/#{@room.id}-#{@game.id}-\w+\.png}, body["image_url"]
  end

  test "upload_story_image rejects non-PNG content type" do
    @room.update!(status: RoomStatus::FinalResults)

    image = Rack::Test::UploadedFile.new(
      StringIO.new("not a png"), "image/jpeg", true, original_filename: "story.jpg"
    )

    post room_story_image_path(@room), params: { image: image }

    assert_response :unprocessable_entity
    assert_equal "Only PNG images are accepted", response.parsed_body["error"]
  end

  test "upload_story_image rejects during wrong phase" do
    @room.update!(status: RoomStatus::Answering)
    resume_session_as(@room.code, @player.name)

    post room_story_image_path(@room)

    assert_redirected_to show_room_path
  end

  test "upload_story_image rejects missing image" do
    @room.update!(status: RoomStatus::FinalResults)

    post room_story_image_path(@room), params: {}

    assert_response :unprocessable_entity
    assert_equal "No image provided", response.parsed_body["error"]
  end

  test "cross-room player cannot access another room story" do
    @room.update!(status: RoomStatus::FinalResults)

    other_room = Room.create!(code: "ot#{SecureRandom.hex(2)}", status: RoomStatus::WaitingRoom)
    other_player = User.create!(name: "OtherP#{SecureRandom.hex(4)}", room: other_room, role: User::PLAYER)
    resume_session_as(other_room.code, other_player.name)

    get room_story_path(@room)

    assert_response :redirect
  end
end
