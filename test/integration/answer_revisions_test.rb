require "test_helper"

# Regression coverage for issue #63: every submission is a new answer revision,
# so a player can reopen and resubmit unchanged text, a delayed
# AnswerSubmittedJob cannot undo a newer edit or reopen, closed rounds reject
# answer writes, and the host and player "answered" counts agree.
class AnswerRevisionsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    suffix = SecureRandom.hex(4)
    @story = stories(:one)
    @room = Room.create!(code: "ar#{suffix}", status: RoomStatus::Answering)
    @game = Game.create!(story: @story, room: @room, next_game_phase_time: 5.minutes.from_now)
    @game_prompt = GamePrompt.create!(game: @game, prompt: prompts(:one), blank: blanks(:one), order: 0)
    @game.update!(current_game_prompt: @game_prompt)
    @room.update!(current_game: @game)

    @creator = User.create!(name: "Creator-ar#{suffix}", room: @room, role: User::CREATOR)
    @player = User.create!(name: "ArOne#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Answering)
    @other = User.create!(name: "Creator-ArTwo#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Answering)

    @host = open_session
    @host.resume_session_as(@room.code, @creator.name)
    resume_session_as(@room.code, @player.name)
    clear_enqueued_jobs
  end

  test "a delayed job from before a reopen does not mark the player answered" do
    post "/answer", params: { prompt_id: @game_prompt.id, text: "cat" }
    assert_enqueued_jobs 1, only: AnswerSubmittedJob

    post change_answer_path(@game_prompt)
    assert_redirected_to game_prompt_path(@game_prompt)

    perform_enqueued_jobs(only: AnswerSubmittedJob)

    assert_equal UserStatus::Answering, @player.reload.status
    assert_counts_agree(0)
  end

  test "a delayed job for an earlier submission cannot override a newer one" do
    post "/answer", params: { prompt_id: @game_prompt.id, text: "cat" }
    stale_job = enqueued_jobs.last
    clear_enqueued_jobs

    post change_answer_path(@game_prompt)
    post "/answer", params: { prompt_id: @game_prompt.id, text: "dog" }
    post change_answer_path(@game_prompt)

    # The first submission's job arrives late, after the player reopened the
    # second submission. It must not flip the player back to Answered.
    perform_enqueued_jobs { ActiveJob::Base.execute(stale_job) }

    assert_equal UserStatus::Answering, @player.reload.status
    assert_counts_agree(0)
  end

  test "reopening and resubmitting unchanged text marks the player answered again" do
    post "/answer", params: { prompt_id: @game_prompt.id, text: "cat" }
    perform_enqueued_jobs(only: AnswerSubmittedJob)
    assert_equal UserStatus::Answered, @player.reload.status
    assert_counts_agree(1)

    post change_answer_path(@game_prompt)
    assert_equal UserStatus::Answering, @player.reload.status
    assert_counts_agree(0)

    assert_enqueued_jobs 1, only: AnswerSubmittedJob do
      post "/answer", params: { prompt_id: @game_prompt.id, text: "cat" }
    end
    assert_redirected_to game_prompt_waiting_path(@game_prompt)
    perform_enqueued_jobs(only: AnswerSubmittedJob)

    assert_equal UserStatus::Answered, @player.reload.status
    assert_equal "cat", answer.text
    assert_equal 3, answer.revision
    assert_counts_agree(1)
  end

  test "a reopen broadcast before the older job publishes keeps the player answering" do
    post "/answer", params: { prompt_id: @game_prompt.id, text: "cat" }
    submitted_answer = answer
    job_room = submitted_answer.game.room
    original_lock = Room.instance_method(:with_lock)
    reopened = false
    user_events = []
    counts = []

    Turbo::StreamsChannel.stub(:broadcast_replace_to, proc { |*args, **options|
      user_events << options[:locals][:completed] if options[:target] == "user_list_user_#{@player.id}"
    }) do
      Turbo::StreamsChannel.stub(:broadcast_action_to, proc { |*args, **options|
        counts << options[:html] if options[:target] == "players-done-count"
      }) do
        job_room.stub(:with_lock, proc { |*args, &block|
          result = original_lock.bind_call(job_room, *args, &block)
          unless reopened
            reopened = true
            post change_answer_path(@game_prompt)
          end
          result
        }) do
          AnswerSubmittedJob.perform_now(submitted_answer, submitted_answer.revision)
        end
      end
    end

    assert reopened
    assert_equal UserStatus::Answering, @player.reload.status
    assert_equal [ false ], user_events
    assert_equal [ "0 of 2" ], counts
  end

  test "a closed round rejects new and changed answers" do
    post "/answer", params: { prompt_id: @game_prompt.id, text: "cat" }
    perform_enqueued_jobs(only: AnswerSubmittedJob)
    @room.update!(status: RoomStatus::Voting)
    User.players.where(room: @room).update_all(status: UserStatus::Voting)
    revision = answer.revision

    assert_no_enqueued_jobs(only: AnswerSubmittedJob) do
      post "/answer", params: { prompt_id: @game_prompt.id, text: "dog" }
    end
    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal "cat", answer.text
    assert_equal revision, answer.revision

    post change_answer_path(@game_prompt)
    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal UserStatus::Voting, @player.reload.status
    assert_equal revision, answer.revision
  end

  test "a closed round rejects a first answer from a player who never submitted" do
    @room.update!(status: RoomStatus::Voting)

    assert_no_difference("Answer.count") do
      post "/answer", params: { prompt_id: @game_prompt.id, text: "late" }
    end
    assert_redirected_to game_prompt_voting_path(@game_prompt)
  end

  test "answers for a prompt that is no longer current are rejected" do
    next_prompt = GamePrompt.create!(game: @game, prompt: prompts(:two), blank: blanks(:two), order: 1)
    @game.update!(current_game_prompt: next_prompt)

    assert_no_difference("Answer.count") do
      post "/answer", params: { prompt_id: @game_prompt.id, text: "old round" }
    end
    assert_redirected_to game_prompt_path(next_prompt)

    post change_answer_path(@game_prompt)
    assert_redirected_to game_prompt_path(next_prompt)
  end

  private

  def answer
    Answer.find_by!(game_prompt: @game_prompt, user: @player, game: @game)
  end

  # Player pages read Room#answer_progress; the host status page renders its
  # own count from the player list. Both must report the same numbers.
  def assert_counts_agree(expected_answered)
    assert_equal [ expected_answered, 2 ], @room.reload.answer_progress

    @host.get room_status_path(@room)
    @host.assert_response :success
    host_count = @host.css_select("#answers-status").first.text.squish
    assert_equal "#{expected_answered} of 2 players have answered", host_count
  end
end
