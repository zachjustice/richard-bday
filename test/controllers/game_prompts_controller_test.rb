require "test_helper"

class GamePromptsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @room = rooms(:one)
    @user = users(:one)
    @game = games(:one)
    @game_prompt = game_prompts(:one)

    # Clean up any existing answers and votes for this user to avoid unique constraint issues
    Answer.where(user_id: @user.id).delete_all
    Vote.where(user_id: @user.id).delete_all

    # Set up the room with the current game
    @room.update!(current_game_id: @game.id, status: RoomStatus::Answering)
    @game.update!(current_game_prompt_id: @game_prompt.id, next_game_phase_time: 30.seconds.from_now)
    @user.update!(room_id: @room.id)
    resume_session_as(@room.code, @user.name)
  end

  # Tests for GamePromptsController#show

  test "show should display the prompt when no answer exists" do
    # Ensure no answer exists
    Answer.where(user_id: @user.id, game_prompt_id: @game_prompt.id).delete_all

    get "/game_prompts/#{@game_prompt.id}"

    assert_response :success
    assert_select "body" # Just verify page renders
  end

  test "show should pre-fill answer when answer already exists" do
    # Create an answer for this user and prompt
    Answer.create!(
      user_id: @user.id,
      game_prompt_id: @game_prompt.id,
      game_id: @game.id,
      text: "Test answer"
    )

    get "/game_prompts/#{@game_prompt.id}"

    # The page renders with the existing answer pre-filled
    assert_response :success
    assert_select "textarea", text: /Test answer/
  end

  test "show does not render countdown auto-submitter when game is dev_seeded" do
    Answer.where(user_id: @user.id, game_prompt_id: @game_prompt.id).delete_all
    @game.update!(dev_seeded: true)

    get "/game_prompts/#{@game_prompt.id}"

    assert_response :success
    assert_select "[data-controller='auto-submitter']", false,
      "auto-submitter should not render when game.dev_seeded? is true"
    assert_select "[data-auto-submitter-target='container']", false,
      "auto-submitter countdown container should not render when dev_seeded"
  end

  test "show renders countdown auto-submitter when game is not dev_seeded" do
    Answer.where(user_id: @user.id, game_prompt_id: @game_prompt.id).delete_all
    @game.update!(dev_seeded: false)

    get "/game_prompts/#{@game_prompt.id}"

    assert_response :success
    assert_select "[data-controller='auto-submitter']", 1
  end

  test "show should check answer existence for current user only" do
    # Create answer for different user
    other_user = users(:two)
    Answer.create!(
      user_id: other_user.id,
      game_prompt_id: @game_prompt.id,
      game_id: @game.id,
      text: "Other user answer"
    )

    # Ensure current user has no answer
    Answer.where(user_id: @user.id, game_prompt_id: @game_prompt.id).delete_all

    get "/game_prompts/#{@game_prompt.id}"

    # Should show the prompt, not redirect
    assert_response :success
  end

  test "show should require authentication" do
    # Create a new session without authentication
    end_session

    get "/game_prompts/#{@game_prompt.id}"

    # Will redirect to login or waiting (if fixtures have answer)
    assert_response :redirect
  end

  # Tests for GamePromptsController#waiting

  test "waiting should display waiting page when room status is Answering" do
    @room.update!(status: RoomStatus::Answering)

    get "/game_prompts/#{@game_prompt.id}/waiting"

    assert_response :success
  end

  test "waiting should redirect to voting when room status is Voting" do
    @room.update!(status: RoomStatus::Voting)

    get "/game_prompts/#{@game_prompt.id}/waiting"

    assert_redirected_to controller: "game_prompts", action: "voting", id: @game_prompt.id
  end

  test "waiting should load the correct game prompt" do
    @room.update!(status: RoomStatus::Answering)

    get "/game_prompts/#{@game_prompt.id}/waiting"

    assert_response :success
    # The page should render without error, implying game_prompt was loaded
  end

  test "waiting should require authentication" do
    end_session

    get "/game_prompts/#{@game_prompt.id}/waiting"

    assert_response :redirect
  end

  # Tests for GamePromptsController#change_answer

  test "change_answer should update user status and redirect to show" do
    @user.update!(status: UserStatus::Answered)

    post "/game_prompts/#{@game_prompt.id}/change_answer"

    assert_redirected_to controller: "game_prompts", action: "show", id: @game_prompt.id
    @user.reload
    assert_equal UserStatus::Answering, @user.status
  end

  # Tests for GamePromptsController#voting

  test "voting should display voting page when no vote exists" do
    # Room must be in Voting status to access voting page
    @room.update!(status: RoomStatus::Voting)

    # Ensure no vote exists
    Vote.where(user_id: @user.id, game_prompt_id: @game_prompt.id).delete_all

    # Create some answers to vote on
    Answer.where(user_id: users(:two).id, game_prompt_id: @game_prompt.id).delete_all
    Answer.create!(
      user_id: users(:two).id,
      game_prompt_id: @game_prompt.id,
      game_id: @game.id,
      text: "Answer 1"
    )

    get "/game_prompts/#{@game_prompt.id}/voting"

    assert_response :success
  end

  test "voting page renders even when vote already exists" do
    # Room must be in Voting status to access voting page
    @room.update!(status: RoomStatus::Voting)

    # Create a vote for this user
    answer = Answer.create!(
      user_id: users(:two).id,
      game_prompt_id: @game_prompt.id,
      game_id: @game.id,
      text: "Answer to vote for"
    )
    Vote.create!(
      user_id: @user.id,
      answer_id: answer.id,
      game_id: @game.id,
      game_prompt_id: @game_prompt.id
    )

    get "/game_prompts/#{@game_prompt.id}/voting"

    # Page renders successfully (user can see voting page even if voted)
    assert_response :success
  end

  test "voting should exclude current user's answer from voting options" do
    # Room must be in Voting status to access voting page
    @room.update!(status: RoomStatus::Voting)

    # Ensure no vote exists
    Vote.where(user_id: @user.id, game_prompt_id: @game_prompt.id).delete_all

    # Create answer from current user
    Answer.create!(
      user_id: @user.id,
      game_prompt_id: @game_prompt.id,
      game_id: @game.id,
      text: "Current user answer"
    )

    # Create answer from other user
    Answer.where(user_id: users(:two).id, game_prompt_id: @game_prompt.id).delete_all
    Answer.create!(
      user_id: users(:two).id,
      game_prompt_id: @game_prompt.id,
      game_id: @game.id,
      text: "Other user answer"
    )

    get "/game_prompts/#{@game_prompt.id}/voting"

    assert_response :success
    # Verify that current user's answer is not shown as a voting option
    assert_select "body" do
      assert_select "*", text: /Current user answer/, count: 0
      assert_select "*", text: /Other user answer/
    end
  end

  test "voting should load answers for current game and prompt" do
    # Room must be in Voting status to access voting page
    @room.update!(status: RoomStatus::Voting)

    # Ensure no vote exists
    Vote.where(user_id: @user.id, game_prompt_id: @game_prompt.id).delete_all

    # Create answer for current game prompt
    Answer.where(user_id: users(:two).id, game_prompt_id: @game_prompt.id).delete_all
    Answer.create!(
      user_id: users(:two).id,
      game_prompt_id: @game_prompt.id,
      game_id: @game.id,
      text: "Answer for current prompt"
    )

    # Create answer for different game prompt (shouldn't appear)
    other_prompt = game_prompts(:two)
    Answer.where(user_id: users(:two).id, game_prompt_id: other_prompt.id).delete_all
    Answer.create!(
      user_id: users(:two).id,
      game_prompt_id: other_prompt.id,
      game_id: @game.id,
      text: "Answer for different prompt"
    )

    get "/game_prompts/#{@game_prompt.id}/voting"

    assert_response :success
    # Verify only answers for current game prompt are shown
    assert_select "body" do
      assert_select "*", text: /Answer for current prompt/
      assert_select "*", text: /Answer for different prompt/, count: 0
    end
  end

  test "voting should require authentication" do
    end_session

    get "/game_prompts/#{@game_prompt.id}/voting"

    assert_response :redirect
  end

  # Tests for GamePromptsController#results

  test "results should display results page when room status is Results" do
    @room.update!(status: RoomStatus::Results)

    get "/game_prompts/#{@game_prompt.id}/results"

    assert_response :success
  end

  test "navigator results advance form names the round on screen" do
    @user.update!(role: User::NAVIGATOR)
    @room.update!(status: RoomStatus::Results)

    get "/game_prompts/#{@game_prompt.id}/results"

    assert_response :success
    assert_select "form[action=?] input[type=hidden][name=game_prompt_id][value=?]",
      "/rooms/#{@room.id}/next", @game_prompt.id.to_s
  end

  test "results should redirect to show when room status is Answering" do
    @room.update!(status: RoomStatus::Answering)

    get "/game_prompts/#{@game_prompt.id}/results"

    assert_redirected_to controller: "game_prompts", action: "show", id: @game_prompt.id
  end

  test "results should use current game prompt id for redirect when status is Answering" do
    @room.update!(status: RoomStatus::Answering)
    current_prompt = @game.current_game_prompt

    get "/game_prompts/#{@game_prompt.id}/results"

    assert_redirected_to controller: "game_prompts", action: "show", id: current_prompt.id
  end

  test "results should handle missing current game prompt gracefully" do
    @room.update!(status: RoomStatus::Results)

    get "/game_prompts/#{@game_prompt.id}/results"

    # Should render successfully when status is not Answering
    assert_response :success
  end

  test "results should require authentication" do
    end_session
    @room.update!(status: RoomStatus::Results)

    get "/game_prompts/#{@game_prompt.id}/results"

    # Results page should still render or redirect
    assert_response :redirect
  end

  # Tests for GamePromptsController#tooltip

  test "tooltip should render tooltip content" do
    # Create some answers and votes for the game prompt
    answer = Answer.create!(
      user_id: users(:two).id,
      game_prompt_id: @game_prompt.id,
      game_id: @game.id,
      text: "Test answer for tooltip"
    )

    get "/game_prompts/#{@game_prompt.id}/tooltip"

    assert_response :success
  end

  # Tests for room status transitions

  test "waiting should redirect to voting when room status transitions" do
    @room.update!(status: RoomStatus::Voting)

    get "/game_prompts/#{@game_prompt.id}/waiting"

    assert_redirected_to controller: "game_prompts", action: "voting", id: @game_prompt.id
  end
end

class AudienceGamePromptsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @room = rooms(:one)
    @game = games(:one)
    @game_prompt = game_prompts(:one)

    @room.update!(current_game_id: @game.id)
    @game.update!(current_game_prompt_id: @game_prompt.id, next_game_phase_time: 30.seconds.from_now)

    # Create answers for the voting page
    Answer.where(game_prompt_id: @game_prompt.id, game_id: @game.id).delete_all
    player = users(:one)
    player.update!(room_id: @room.id)
    Answer.create!(user: player, game: @game, game_prompt: @game_prompt, text: "Player answer")

    @audience_user = User.create!(name: "AudienceGP", room: @room, role: User::AUDIENCE)
    resume_session_as(@room.code, @audience_user.name)
  end

  test "audience user redirected to waiting during answering phase" do
    @room.update!(status: RoomStatus::Answering)

    get "/game_prompts/#{@game_prompt.id}"

    assert_response :redirect
  end

  test "audience user not redirected when already on waiting page during answering phase" do
    @room.update!(status: RoomStatus::Answering)

    get "/game_prompts/#{@game_prompt.id}/waiting"

    assert_response :success
  end

  test "audience user can access voting page" do
    @room.update!(status: RoomStatus::Voting)

    get "/game_prompts/#{@game_prompt.id}/voting"

    assert_response :success
  end

  test "audience user can access results page" do
    @room.update!(status: RoomStatus::Results)

    get "/game_prompts/#{@game_prompt.id}/results"

    assert_response :success
  end

  test "audience user cannot submit an answer" do
    @room.update!(status: RoomStatus::Answering)

    post "/answer", params: { prompt_id: @game_prompt.id, text: "sneaky" }

    assert_response :redirect
    assert_equal 0, Answer.where(user: @audience_user, game_prompt: @game_prompt).count
  end

  test "audience voting page with zero answers offers a way forward" do
    @room.update!(status: RoomStatus::Voting)
    Answer.where(game_prompt_id: @game_prompt.id, game_id: @game.id).delete_all

    get "/game_prompts/#{@game_prompt.id}/voting"

    assert_response :success
    assert_select "#audience-no-answers"
    assert_select "input[type=submit][value='Submit Kudos']", count: 0
    assert_select "a#audience-skip-round[href=?]", game_prompt_results_path(@game_prompt), text: "Continue"

    get game_prompt_results_path(@game_prompt)
    assert_response :success
  end

  test "audience can skip the final round's kudos and reach the story" do
    @room.update!(status: RoomStatus::FinalResults)

    get "/game_prompts/#{@game_prompt.id}/voting"

    assert_response :success
    assert_select "input[type=submit][value='Submit Kudos']"
    assert_select "a#audience-skip-round[href=?]", game_prompt_results_path(@game_prompt), text: "Skip kudos this round"

    assert_no_difference("Vote.count") do
      get game_prompt_results_path(@game_prompt)
    end
    assert_redirected_to room_story_path(@room)
  end

  test "audience skipping a past round lands on the current round" do
    other_prompt = Prompt.create!(description: "Next round prompt", tags: "noun", creator: @game_prompt.prompt.creator)
    next_prompt = GamePrompt.create!(game: @game, prompt: other_prompt, blank: @game_prompt.blank, order: @game_prompt.order + 1)
    @game.update!(current_game_prompt_id: next_prompt.id)
    @room.update!(status: RoomStatus::Answering)

    get "/game_prompts/#{@game_prompt.id}/voting"
    assert_response :success
    assert_select "a#audience-skip-round"

    get game_prompt_results_path(@game_prompt)
    assert_redirected_to game_prompt_waiting_path(next_prompt)
  end
end
