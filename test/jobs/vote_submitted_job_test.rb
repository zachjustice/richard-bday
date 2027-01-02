require "test_helper"
require_relative "phase_interleaving_helper"

class VoteSubmittedJobTest < ActiveSupport::TestCase
  include PhaseInterleavingHelper
  def setup
    suffix = SecureRandom.hex(4)

    # Stub broadcasts to prevent ActionCable errors
    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_action_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_append_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_remove_to) { |*| }

    @room = Room.create!(code: "vs#{suffix}", status: RoomStatus::Voting, voting_style: "vote_once")
    @story = Story.create!(title: "VSJ #{suffix}", text: "test", original_text: "test", published: true)
    @game = Game.create!(story: @story, room: @room)
    @blank = Blank.create!(story: @story, tags: "noun")
    @editor = Editor.create!(username: "vs#{suffix}", email: "vs#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @prompt = Prompt.create!(description: "VSJ prompt #{suffix}", tags: "noun", creator: @editor)
    @game_prompt = GamePrompt.create!(game: @game, prompt: @prompt, blank: @blank, order: 0)
    @room.update!(current_game: @game)
    @game.update!(current_game_prompt: @game_prompt)

    @user1 = User.create!(name: "VS1#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Voting)
    @user2 = User.create!(name: "VS2#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Voting)

    @answer1 = Answer.create!(game_prompt: @game_prompt, game: @game, user: @user1, text: "alpha")
    @answer2 = Answer.create!(game_prompt: @game_prompt, game: @game, user: @user2, text: "bravo")
  end

  test "a new prompt during vote processing cannot be overwritten by a stale vote" do
    next_blank = Blank.create!(story: @story, tags: "adj")
    next_prompt = Prompt.create!(description: "VSJ next #{SecureRandom.hex(4)}", tags: "adj", creator: @editor)
    next_game_prompt = GamePrompt.create!(game: @game, prompt: next_prompt, blank: next_blank, order: 1)
    vote = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt)

    assert_transition_waits_for_status_write(
      record: vote, job: VoteSubmittedJob,
      transition_status: RoomStatus::Answering, user_status: UserStatus::Answering,
      next_prompt: next_game_prompt
    )
  end

  test "returns early when room status is not Voting" do
    @room.update!(status: RoomStatus::Answering)
    vote = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt)

    VoteSubmittedJob.perform_now(vote)

    @user1.reload
    assert_not_equal UserStatus::Voted, @user1.status
  end

  test "returns early when game_prompt has changed" do
    blank2 = Blank.create!(story: @story, tags: "adj")
    prompt2 = Prompt.create!(description: "VSJ prompt2 #{SecureRandom.hex(4)}", tags: "adj", creator: @editor)
    gp2 = GamePrompt.create!(game: @game, prompt: prompt2, blank: blank2, order: 1)
    @game.update!(current_game_prompt: gp2)

    vote = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt)

    VoteSubmittedJob.perform_now(vote)

    @user1.reload
    assert_not_equal UserStatus::Voted, @user1.status
  end

  test "updates user status to Voted for vote_once style" do
    vote = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt)

    VoteSubmittedJob.perform_now(vote)

    @user1.reload
    assert_equal UserStatus::Voted, @user1.status
  end

  test "calls move_to_results when all players have voted" do
    @user1.update!(status: UserStatus::Voted)
    vote = Vote.create!(user: @user2, answer: @answer1, game: @game, game_prompt: @game_prompt)

    move_called = false
    GamePhasesService.stub_any_instance(:move_to_results, proc { move_called = true }) do
      VoteSubmittedJob.perform_now(vote)
    end
    assert move_called
  end

  test "does not call move_to_results when not all players voted" do
    vote = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt)

    move_called = false
    GamePhasesService.stub_any_instance(:move_to_results, proc { move_called = true }) do
      VoteSubmittedJob.perform_now(vote)
    end
    assert_not move_called
  end

  test "does not mark user as Voted until all ranks submitted for ranked_top_3" do
    @room.update!(voting_style: "ranked_top_3")
    # Add a 3rd user/answer so there are 2 other answers (user1 can vote on answer2 and answer3)
    user3 = User.create!(name: "VS3#{SecureRandom.hex(4)}", room: @room, role: User::PLAYER, status: UserStatus::Voting)
    answer3 = Answer.create!(game_prompt: @game_prompt, game: @game, user: user3, text: "charlie")

    # user1 has 2 other answers to rank, max_ranks is 3, so required_ranks = min(2, 3) = 2
    # Submit only rank 1 — should NOT be marked as Voted
    vote1 = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt, rank: 1)

    VoteSubmittedJob.perform_now(vote1)

    @user1.reload
    assert_not_equal UserStatus::Voted, @user1.status

    # Submit rank 2 — now all required ranks are in, should be marked Voted
    vote2 = Vote.create!(user: @user1, answer: answer3, game: @game, game_prompt: @game_prompt, rank: 2)

    VoteSubmittedJob.perform_now(vote2)

    @user1.reload
    assert_equal UserStatus::Voted, @user1.status
  end

  test "audience vote does not update user status" do
    audience_user = User.create!(name: "AUD#{SecureRandom.hex(4)}", room: @room, role: User::AUDIENCE, status: UserStatus::Voting)
    vote = Vote.create!(user: audience_user, answer: @answer1, game: @game, game_prompt: @game_prompt, vote_type: "audience")

    VoteSubmittedJob.perform_now(vote)

    audience_user.reload
    assert_equal UserStatus::Voting, audience_user.status
  end

  test "audience vote does not trigger move_to_results even when all players voted" do
    @user1.update!(status: UserStatus::Voted)
    @user2.update!(status: UserStatus::Voted)

    audience_user = User.create!(name: "AUD#{SecureRandom.hex(4)}", room: @room, role: User::AUDIENCE)
    vote = Vote.create!(user: audience_user, answer: @answer1, game: @game, game_prompt: @game_prompt, vote_type: "audience")

    move_called = false
    GamePhasesService.stub_any_instance(:move_to_results, proc { move_called = true }) do
      VoteSubmittedJob.perform_now(vote)
    end
    assert_not move_called
  end

  test "selects the winner as part of the Results transition when all players voted" do
    @user1.update!(status: UserStatus::Voted)
    vote = Vote.create!(user: @user2, answer: @answer1, game: @game, game_prompt: @game_prompt)

    VoteSubmittedJob.perform_now(vote)

    assert_equal RoomStatus::Results, @room.reload.status
    assert Answer.where(game_prompt: @game_prompt, won: true).exists?
  end

  test "ranked voting with max_ranks exceeding available answers uses answers_count as required_ranks" do
    @room.update!(voting_style: "ranked_top_3")
    # Only 2 players, so user1 has only 1 other answer to rank
    # max_ranks is 3, answers_count is 1, so required_ranks = min(1, 3) = 1
    # A single vote should mark the user as Voted
    vote = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt, rank: 1)

    VoteSubmittedJob.perform_now(vote)

    @user1.reload
    assert_equal UserStatus::Voted, @user1.status
  end

  test "publishes the voter's checkmark while the round is open" do
    vote = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt)

    broadcasts = capture_broadcasts { VoteSubmittedJob.perform_now(vote) }

    roster = broadcasts.find { |_, options| options[:target] == "user_list_user_#{@user1.id}" }
    assert roster, "expected a roster update"
    assert_equal true, roster[1][:locals][:completed]
    avatar = broadcasts.find { |_, options| options[:target] == "waiting_room_user_#{@user1.id}" }
    assert_equal UserStatus::Voted, avatar[1][:locals][:user].status
  end

  test "a vote accepted before the next round starts publishes no late checkmark" do
    next_blank = Blank.create!(story: @story, tags: "adj")
    next_prompt = Prompt.create!(description: "VSJ late #{SecureRandom.hex(4)}", tags: "adj", creator: @editor)
    next_game_prompt = GamePrompt.create!(game: @game, prompt: next_prompt, blank: next_blank, order: 1)
    vote = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt)
    room = vote.game.room
    original_lock = Room.instance_method(:with_lock)
    lock_calls = 0

    broadcasts = capture_broadcasts do
      room.stub(:with_lock, lambda { |*args, &block|
        lock_calls += 1
        # The next round begins after the status write commits but before
        # the job publishes it.
        if lock_calls == 2
          Room.where(id: room.id).update_all(status: RoomStatus::Answering)
          Game.where(id: @game.id).update_all(current_game_prompt_id: next_game_prompt.id)
          User.where(room_id: room.id).update_all(status: UserStatus::Answering)
        end
        original_lock.bind_call(room, *args, &block)
      }) do
        VoteSubmittedJob.perform_now(vote)
      end
    end

    assert_equal 2, lock_calls
    assert_empty broadcasts, "a late vote must not publish a checkmark into the next round"
    assert_equal UserStatus::Answering, @user1.reload.status
  end

  test "a vote whose player status was reset publishes no checkmark" do
    vote = Vote.create!(user: @user1, answer: @answer2, game: @game, game_prompt: @game_prompt)
    room = vote.game.room
    original_lock = Room.instance_method(:with_lock)
    lock_calls = 0

    broadcasts = capture_broadcasts do
      room.stub(:with_lock, lambda { |*args, &block|
        lock_calls += 1
        User.where(id: @user1.id).update_all(status: UserStatus::Voting) if lock_calls == 2
        original_lock.bind_call(room, *args, &block)
      }) do
        VoteSubmittedJob.perform_now(vote)
      end
    end

    assert_empty broadcasts
  end

  private

  def capture_broadcasts
    broadcasts = []
    record = proc { |*args, **options| broadcasts << [ args, options ] }
    Turbo::StreamsChannel.stub(:broadcast_replace_to, record) do
      Turbo::StreamsChannel.stub(:broadcast_action_to, record) do
        yield
      end
    end
    broadcasts
  end
end
