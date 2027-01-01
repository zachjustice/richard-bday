require "test_helper"
require_relative "phase_interleaving_helper"

class AnswerSubmittedJobTest < ActiveSupport::TestCase
  include PhaseInterleavingHelper
  include ActiveJob::TestHelper
  def setup
    suffix = SecureRandom.hex(4)

    # Stub broadcasts to prevent ActionCable errors
    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_action_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_append_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_remove_to) { |*| }

    @room = Room.create!(code: "as#{suffix}", status: RoomStatus::Answering)
    @story = Story.create!(title: "ASJ #{suffix}", text: "test", original_text: "test", published: true)
    @game = Game.create!(story: @story, room: @room)
    @blank = Blank.create!(story: @story, tags: "noun")
    @editor = Editor.create!(username: "as#{suffix}", email: "as#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @prompt = Prompt.create!(description: "ASJ prompt #{suffix}", tags: "noun", creator: @editor)
    @game_prompt = GamePrompt.create!(game: @game, prompt: @prompt, blank: @blank, order: 0)
    @room.update!(current_game: @game)
    @game.update!(current_game_prompt: @game_prompt)

    @user1 = User.create!(name: "AS1#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Answering)
    @user2 = User.create!(name: "AS2#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Answering)

    @answer1 = Answer.create!(game_prompt: @game_prompt, game: @game, user: @user1, text: "hello")
  end

  test "a vote during answer processing cannot be overwritten by a stale answer" do
    assert_transition_waits_for_status_write(
      record: @answer1, job: AnswerSubmittedJob,
      transition_status: RoomStatus::Voting, user_status: UserStatus::Voted
    )
  end

  test "returns early when room status is not Answering" do
    @room.update!(status: RoomStatus::Voting)

    AnswerSubmittedJob.perform_now(@answer1)

    @user1.reload
    assert_not_equal UserStatus::Answered, @user1.status
  end

  test "returns early when game_prompt has changed" do
    blank2 = Blank.create!(story: @story, tags: "adj")
    prompt2 = Prompt.create!(description: "ASJ prompt2 #{SecureRandom.hex(4)}", tags: "adj", creator: @editor)
    gp2 = GamePrompt.create!(game: @game, prompt: prompt2, blank: blank2, order: 1)
    @game.update!(current_game_prompt: gp2)

    AnswerSubmittedJob.perform_now(@answer1)

    @user1.reload
    assert_not_equal UserStatus::Answered, @user1.status
  end

  test "updates user status to Answered" do
    AnswerSubmittedJob.perform_now(@answer1)

    @user1.reload
    assert_equal UserStatus::Answered, @user1.status
  end

  test "calls move_to_voting when all players have answered" do
    @user1.update!(status: UserStatus::Answered)
    answer2 = Answer.create!(game_prompt: @game_prompt, game: @game, user: @user2, text: "world")

    move_called = false
    GamePhasesService.stub_any_instance(:move_to_voting, proc { move_called = true }) do
      AnswerSubmittedJob.perform_now(answer2)
    end
    assert move_called
  end

  test "does not call move_to_voting when not all players answered" do
    move_called = false
    GamePhasesService.stub_any_instance(:move_to_voting, proc { move_called = true }) do
      AnswerSubmittedJob.perform_now(@answer1)
    end
    assert_not move_called
  end

  # Revisions: a delayed job must not undo a newer edit or reopen.

  test "a job for an older revision does not mark the player answered after a reopen" do
    stale_revision = @answer1.revision
    @answer1.update_columns(revision: stale_revision + 1) # "Change Answer" reopen
    @user1.update!(status: UserStatus::Answering)

    AnswerSubmittedJob.perform_now(@answer1, stale_revision)

    assert_equal UserStatus::Answering, @user1.reload.status
  end

  test "a job for an older revision does not count toward starting voting" do
    Answer.create!(game_prompt: @game_prompt, game: @game, user: @user2, text: "world")
    @user2.update!(status: UserStatus::Answered)
    stale_revision = @answer1.revision
    @answer1.update_columns(revision: stale_revision + 1)

    move_called = false
    GamePhasesService.stub_any_instance(:move_to_voting, proc { move_called = true }) do
      AnswerSubmittedJob.perform_now(@answer1, stale_revision)
    end

    assert_not move_called
    assert_equal UserStatus::Answering, @user1.reload.status
  end

  test "a legacy job without a revision cannot mark a reopened answer as answered" do
    @answer1.update_columns(revision: 1)
    @user1.update!(status: UserStatus::Answering)

    AnswerSubmittedJob.perform_now(@answer1)

    assert_equal UserStatus::Answering, @user1.reload.status
  end

  test "a reopen after the job counts everyone prevents voting" do
    @user1.update!(status: UserStatus::Answered)
    answer2 = Answer.create!(game_prompt: @game_prompt, game: @game, user: @user2, text: "world")
    service = GamePhasesService.new(@room)

    GamePhasesService.stub(:new, proc { |_room|
      @room.with_lock do
        @answer1.update_columns(revision: @answer1.reload.revision + 1)
        @user1.update!(status: UserStatus::Answering)
      end
      service
    }) do
      AnswerSubmittedJob.perform_now(answer2, answer2.revision)
    end

    assert_equal RoomStatus::Answering, @room.reload.status
    assert_equal UserStatus::Answering, @user1.reload.status
  end

  test "the job for the current revision marks the player answered" do
    @answer1.update!(text: "hello", revision: @answer1.revision + 1)

    AnswerSubmittedJob.perform_now(@answer1, @answer1.revision)

    assert_equal UserStatus::Answered, @user1.reload.status
  end

  test "resubmitting unchanged text enqueues a job for the new revision" do
    assert_enqueued_with(job: AnswerSubmittedJob, args: [ @answer1, @answer1.revision + 1 ]) do
      @answer1.update!(text: @answer1.text, revision: @answer1.revision + 1)
    end
  end

  test "non-submission updates do not enqueue the job" do
    assert_no_enqueued_jobs(only: AnswerSubmittedJob) do
      @answer1.update!(smoothed_text: "smooth")
      @answer1.update!(won: true)
    end
  end
end
