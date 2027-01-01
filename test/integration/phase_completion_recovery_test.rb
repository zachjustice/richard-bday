require "minitest/mock"
require "test_helper"

# Regression coverage for issue #62: timers and submissions left over from an
# ended game change nothing, and an Answering or Voting phase whose timer was
# lost or failed is completed once by the next page request.
class PhaseCompletionRecoveryTest < ActionDispatch::IntegrationTest
  setup do
    suffix = SecureRandom.hex(4)
    @room = Room.create!(code: "pr#{suffix}", status: RoomStatus::WaitingRoom)
    @creator = User.create!(name: "Creator-pr#{suffix}", room: @room, role: User::CREATOR)
    @player = User.create!(name: "PlayerPR#{suffix}", room: @room, role: User::PLAYER)
    @other = User.create!(name: "OtherPR#{suffix}", room: @room, role: User::PLAYER)

    resume_session_as(@room.code, @creator.name)
    start_game
  end

  #################################################
  # Stale jobs after reset
  #################################################

  test "timers and submissions from an ended game do nothing in the next game" do
    old_game = @room.current_game
    old_prompt_id = old_game.current_game_prompt_id
    old_answer = Answer.create!(game: old_game, game_prompt_id: old_prompt_id, user: @player, text: "stale")

    post end_room_game_path(@room)
    assert_equal RoomStatus::WaitingRoom, @room.reload.status
    start_game
    before = snapshot

    AnsweringTimesUpJob.perform_now(@room, old_prompt_id, old_game.id)
    AnsweringTimesUpJob.perform_now(@room, old_prompt_id) # enqueued before game IDs were passed
    AnswerSubmittedJob.perform_now(old_answer)
    assert_equal before, snapshot
    assert_equal [ UserStatus::Answering ], User.players.where(room: @room).distinct.pluck(:status)

    # Even with the room in Voting, the old game's timer cannot end the round.
    assert GamePhasesService.new(@room).move_to_voting(
      expected_game_id: @room.current_game_id, expected_game_prompt_id: @room.current_game.current_game_prompt_id)
    before = snapshot
    VotingTimesUpJob.perform_now(@room, old_prompt_id, old_game.id)
    VotingTimesUpJob.perform_now(@room, old_prompt_id)
    assert_equal before, snapshot
    assert_not Answer.where(game_prompt_id: [ old_prompt_id, @room.current_game.current_game_prompt_id ], won: true).exists?
  end

  #################################################
  # Overdue phase recovery
  #################################################

  test "an overdue Answering phase moves to Voting when a waiting player polls" do
    make_overdue
    resume_session_as(@room.code, @player.name)
    prompt = @room.current_game.current_game_prompt

    get check_room_navigation_path(@room), params: {
      current_path: game_prompt_waiting_path(prompt), submitted_phase: RoomStatus::Answering
    }

    assert_equal game_prompt_voting_path(prompt), response.parsed_body["redirect_to"]
    assert_equal RoomStatus::Voting, @room.reload.status
    assert_operator @room.current_game.next_game_phase_time, :>, Time.current
    assert @room.current_game.voting_timer_job_id
  end

  test "an overdue Answering phase moves to Voting when a player loads the prompt" do
    make_overdue
    resume_session_as(@room.code, @player.name)
    prompt = @room.current_game.current_game_prompt

    get game_prompt_path(prompt)

    assert_redirected_to game_prompt_voting_path(prompt)
    assert_equal RoomStatus::Voting, @room.reload.status
  end

  test "an overdue Voting phase reaches Results with one winner on the host status page" do
    enter_voting
    make_overdue

    get room_status_path(@room)

    assert_response :success
    assert_equal RoomStatus::Results, @room.reload.status
    assert_equal 1, Answer.where(game_prompt_id: @room.current_game.current_game_prompt_id, won: true).count

    # Later polls and the late timer find the phase already complete.
    get room_status_path(@room)
    VotingTimesUpJob.perform_now(@room, @room.current_game.current_game_prompt_id, @room.current_game_id)
    assert_equal RoomStatus::Results, @room.reload.status
    assert_equal 1, Answer.where(game_prompt_id: @room.current_game.current_game_prompt_id, won: true).count
  end

  test "a Voting phase whose timer job failed recovers once it is overdue" do
    enter_voting
    game = @room.current_game

    assert_raises(RuntimeError) do
      SelectWinnerService.stub(:new, proc { raise "database busy" }) do
        VotingTimesUpJob.perform_now(@room, game.current_game_prompt_id, game.id)
      end
    end
    assert_equal RoomStatus::Voting, @room.reload.status

    make_overdue
    get room_status_path(@room)

    assert_equal RoomStatus::Results, @room.reload.status
    assert_equal 1, Answer.where(game_prompt_id: game.current_game_prompt_id, won: true).count
  end

  test "a phase is left to its timer until the grace period has passed" do
    @room.current_game.update!(next_game_phase_time: 1.second.ago)

    get room_status_path(@room)
    assert_equal RoomStatus::Answering, @room.reload.status

    travel GamePhasesService::OVERDUE_GRACE_SECONDS + 1.second do
      get room_status_path(@room)
    end
    assert_equal RoomStatus::Voting, @room.reload.status
  end

  test "requests outside Answering and Voting never advance the room" do
    enter_voting
    GamePhasesService.new(@room).move_to_results(
      expected_game_id: @room.current_game_id, expected_game_prompt_id: @room.current_game.current_game_prompt_id)
    make_overdue
    before = snapshot

    get room_status_path(@room)

    assert_equal before, snapshot
  end

  private

  def start_game
    post initialize_room_path(@room)
    post start_room_path(@room), params: { story: stories(:one).id }
    assert_equal RoomStatus::Answering, @room.reload.status
  end

  def enter_voting
    game = @room.current_game
    Answer.create!(game: game, game_prompt_id: game.current_game_prompt_id, user: @player, text: "alpha")
    Answer.create!(game: game, game_prompt_id: game.current_game_prompt_id, user: @other, text: "bravo")
    assert GamePhasesService.new(@room).move_to_voting(expected_game_id: game.id, expected_game_prompt_id: game.current_game_prompt_id)
    @room.reload
  end

  def make_overdue
    @room.reload.current_game.update!(next_game_phase_time: 1.minute.ago)
  end

  def snapshot
    @room.reload
    game = @room.current_game
    [ @room.status, @room.current_game_id, game&.current_game_prompt_id, game&.next_game_phase_time,
      game&.answering_timer_job_id, game&.voting_timer_job_id ]
  end
end
