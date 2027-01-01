# frozen_string_literal: true

require "test_helper"

class AnswerSmoothingJobTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  def setup
    # Create isolated test data to avoid fixture conflicts
    suffix = SecureRandom.hex(4)
    @room = Room.create!(code: "job#{suffix}", status: RoomStatus::WaitingRoom, smooth_answers: true)
    @story = Story.create!(title: "JobTest Story #{suffix}", text: "Test text", original_text: "Test", published: true)
    @game = Game.create!(story: @story, room: @room)
    @room.update!(current_game: @game)
    @blank = Blank.create!(story: @story, tags: "noun")
    @editor = Editor.create!(username: "job#{suffix}", email: "job#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @prompt = Prompt.create!(description: "Test prompt", tags: "action", creator: @editor)
    @game_prompt = GamePrompt.create!(game: @game, prompt: @prompt, blank: @blank, order: 0)
    @user = User.create!(name: "Job#{suffix[0..5]}", room: @room, role: User::PLAYER)

    @answer = Answer.create!(
      game_prompt: @game_prompt,
      game: @game,
      user: @user,
      text: "I go to the doctor",
      won: true
    )
  end

  test "skips non-winning answers" do
    @answer.update!(won: false)

    AnswerSmoothingService.stub_any_instance(:call, "smoothed text") do
      AnswerSmoothingJob.perform_now(@answer)
    end

    @answer.reload
    assert_nil @answer.smoothed_text
  end

  test "skips if smoothed_text already present" do
    @answer.update!(smoothed_text: "already smoothed")

    service_called = false
    AnswerSmoothingService.stub_any_instance(:call, -> { service_called = true; "new smoothed" }) do
      AnswerSmoothingJob.perform_now(@answer)
    end

    @answer.reload
    assert_equal "already smoothed", @answer.smoothed_text
  end

  test "skips if room has smooth_answers disabled" do
    @room.update!(smooth_answers: false)

    AnswerSmoothingService.stub_any_instance(:call, "smoothed text") do
      AnswerSmoothingJob.perform_now(@answer)
    end

    @answer.reload
    assert_nil @answer.smoothed_text
  end

  test "calls service and saves result when text differs" do
    AnswerSmoothingService.stub_any_instance(:call, "went to the doctor") do
      AnswerSmoothingJob.perform_now(@answer)
    end

    @answer.reload
    assert_equal "went to the doctor", @answer.smoothed_text
  end

  test "does not update if smoothed matches original" do
    AnswerSmoothingService.stub_any_instance(:call, @answer.text) do
      AnswerSmoothingJob.perform_now(@answer)
    end

    @answer.reload
    assert_nil @answer.smoothed_text
  end

  test "does not update if service returns blank" do
    AnswerSmoothingService.stub_any_instance(:call, "") do
      AnswerSmoothingJob.perform_now(@answer, @answer.revision)
    end

    assert_nil @answer.reload.smoothed_text
  end

  test "retries a transient failure and saves the later result" do
    calls = 0
    error = connection_error
    flaky = lambda do
      calls += 1
      raise error if calls == 1
      "went to the doctor"
    end

    AnswerSmoothingService.stub_any_instance(:call, flaky) do
      perform_enqueued_jobs do
        AnswerSmoothingJob.perform_later(@answer, @answer.revision)
      end
    end

    assert_equal 2, calls
    assert_equal "went to the doctor", @answer.reload.smoothed_text
  end

  test "retries every transient error class" do
    errors = [
      connection_error,
      Anthropic::Errors::APITimeoutError.new(url: URI("https://api.anthropic.com")),
      status_error(Anthropic::Errors::InternalServerError, 529),
      status_error(Anthropic::Errors::RateLimitError, 429)
    ]

    errors.each do |error|
      @answer.update_columns(smoothed_text: nil)
      calls = 0
      flaky = lambda do
        calls += 1
        raise error if calls == 1
        "went to the doctor"
      end

      AnswerSmoothingService.stub_any_instance(:call, flaky) do
        perform_enqueued_jobs do
          AnswerSmoothingJob.perform_later(@answer, @answer.revision)
        end
      end

      assert_equal 2, calls, "expected a retry for #{error.class}"
      assert_equal "went to the doctor", @answer.reload.smoothed_text
    end
  end

  test "retries with unchanged output and saves nothing" do
    calls = 0
    original = @answer.text
    error = connection_error
    flaky = lambda do
      calls += 1
      raise error if calls == 1
      original
    end

    AnswerSmoothingService.stub_any_instance(:call, flaky) do
      perform_enqueued_jobs do
        AnswerSmoothingJob.perform_later(@answer, @answer.revision)
      end
    end

    assert_equal 2, calls
    assert_nil @answer.reload.smoothed_text
    assert_equal @answer.text, @answer.display_text
  end

  test "keeps the original text after retries are exhausted" do
    calls = 0
    error = connection_error
    failing = ->(*) { calls += 1; raise error }

    AnswerSmoothingService.stub_any_instance(:call, failing) do
      perform_enqueued_jobs do
        AnswerSmoothingJob.perform_later(@answer, @answer.revision)
      end
    end

    assert_equal AnswerSmoothingJob::ATTEMPTS, calls
    @answer.reload
    assert_nil @answer.smoothed_text
    assert_equal "I go to the doctor", @answer.display_text
  end

  test "non-transient API failures fall back without retrying" do
    calls = 0
    mock_client = Object.new
    mock_client.define_singleton_method(:messages) { calls += 1; raise StandardError, "bad request" }

    AnswerSmoothingService.stub_any_instance(:anthropic_client, mock_client) do
      perform_enqueued_jobs do
        AnswerSmoothingJob.perform_later(@answer, @answer.revision)
      end
    end

    assert_equal 1, calls
    assert_nil @answer.reload.smoothed_text
  end

  test "skips a job enqueued for an older revision" do
    stale_revision = @answer.revision
    @answer.update_columns(revision: stale_revision + 1)

    service_called = false
    AnswerSmoothingService.stub_any_instance(:call, -> { service_called = true; "went to the doctor" }) do
      AnswerSmoothingJob.perform_now(@answer.reload, stale_revision)
    end

    refute service_called
    assert_nil @answer.reload.smoothed_text
  end

  test "a late result does not overwrite a revision made during smoothing" do
    revision = @answer.revision
    answer_id = @answer.id
    late = lambda do
      Answer.where(id: answer_id).update_all(text: "I ate soup", revision: revision + 1)
      "went to the doctor"
    end

    AnswerSmoothingService.stub_any_instance(:call, late) do
      AnswerSmoothingJob.perform_now(@answer, revision)
    end

    @answer.reload
    assert_nil @answer.smoothed_text
    assert_equal "I ate soup", @answer.display_text
  end

  test "a late result does not overwrite text changed without a revision bump" do
    answer_id = @answer.id
    late = lambda do
      Answer.where(id: answer_id).update_all(text: "I ate soup")
      "went to the doctor"
    end

    AnswerSmoothingService.stub_any_instance(:call, late) do
      AnswerSmoothingJob.perform_now(@answer, @answer.revision)
    end

    assert_nil @answer.reload.smoothed_text
  end

  test "a late result does not replace smoothing saved by another job" do
    answer_id = @answer.id
    late = lambda do
      Answer.where(id: answer_id).update_all(smoothed_text: "went to a doctor")
      "went to the doctor"
    end

    AnswerSmoothingService.stub_any_instance(:call, late) do
      AnswerSmoothingJob.perform_now(@answer, @answer.revision)
    end

    assert_equal "went to a doctor", @answer.reload.smoothed_text
  end

  test "a late result does not replace an answer that lost its win" do
    answer_id = @answer.id
    late = lambda do
      Answer.where(id: answer_id).update_all(won: false)
      "went to the doctor"
    end

    AnswerSmoothingService.stub_any_instance(:call, late) do
      AnswerSmoothingJob.perform_now(@answer, @answer.revision)
    end

    assert_nil @answer.reload.smoothed_text
  end

  test "a result that arrives after the final story is shown is discarded" do
    room = @room
    late = lambda do
      room.update!(status: RoomStatus::FinalResults)
      "went to the doctor"
    end

    AnswerSmoothingService.stub_any_instance(:call, late) do
      AnswerSmoothingJob.perform_now(@answer, @answer.revision)
    end
    story_before = FinalStoryService.new(@game).call[:blank_id_to_answer_text]

    assert_nil @answer.reload.smoothed_text
    assert_equal "I go to the doctor", story_before["{#{@blank.id}}"].first
  end

  test "discards results during credits and after the room moves to another game" do
    @room.update!(status: RoomStatus::Credits)
    AnswerSmoothingService.stub_any_instance(:call, "went to the doctor") do
      AnswerSmoothingJob.perform_now(@answer, @answer.revision)
    end
    assert_nil @answer.reload.smoothed_text

    other_game = Game.create!(story: @story, room: @room)
    @room.update!(current_game: other_game, status: RoomStatus::Answering)
    AnswerSmoothingService.stub_any_instance(:call, "went to the doctor") do
      AnswerSmoothingJob.perform_now(@answer, @answer.revision)
    end
    assert_nil @answer.reload.smoothed_text
  end

  test "saves the result while the game is still in progress" do
    @room.update!(status: RoomStatus::Results)

    AnswerSmoothingService.stub_any_instance(:call, "went to the doctor") do
      AnswerSmoothingJob.perform_now(@answer, @answer.revision)
    end

    assert_equal "went to the doctor", @answer.reload.smoothed_text
  end

  private

  def connection_error
    Anthropic::Errors::APIConnectionError.new(url: URI("https://api.anthropic.com"))
  end

  def status_error(klass, status)
    klass.new(url: URI("https://api.anthropic.com"), status: status, headers: {}, body: nil, request: nil, response: nil, message: "error")
  end
end
