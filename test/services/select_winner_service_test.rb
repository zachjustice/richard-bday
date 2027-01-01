# frozen_string_literal: true

require "test_helper"
require "timeout"

class SelectWinnerServiceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @room = rooms(:one)
    @game = games(:one)
    @game_prompt = game_prompts(:one)

    @room.update!(status: RoomStatus::Voting, current_game: @game)
    @game.update!(current_game_prompt: @game_prompt)

    # Create a creator user for the room (needed for default answer fallback)
    @creator = User.create!(name: "Creator-test", room: @room, role: User::CREATOR, avatar: User::CREATOR_AVATAR)

    # Create player users with unique avatars
    @player1 = User.create!(name: "Player1", room: @room, role: User::PLAYER, avatar: User.available_avatars(@room.id).first)
    @player2 = User.create!(name: "Player2", room: @room, role: User::PLAYER, avatar: User.available_avatars(@room.id).first)

    # Clear fixture answers so tests have a known starting state
    Answer.where(game_prompt: @game_prompt).destroy_all

    # Create answers for the game prompt
    @answer1 = Answer.create!(game_prompt: @game_prompt, game: @game, user: @player1, text: "Answer 1")
    @answer2 = Answer.create!(game_prompt: @game_prompt, game: @game, user: @player2, text: "Answer 2")
  end

  test "selects winner by most votes" do
    # Player2's answer gets more votes
    Vote.create!(user: @player1, answer: @answer2, game: @game, game_prompt: @game_prompt, vote_type: "player", rank: 1)

    SelectWinnerService.new(@game_prompt, @room).call

    assert @answer2.reload.won?
    assert_not @answer1.reload.won?
  end

  test "ties go to the earliest answer, every time" do
    # Both answers get equal votes -- each player votes for the other
    Vote.create!(user: @player1, answer: @answer2, game: @game, game_prompt: @game_prompt, vote_type: "player", rank: 1)
    Vote.create!(user: @player2, answer: @answer1, game: @game, game_prompt: @game_prompt, vote_type: "player", rank: 1)

    returned = SelectWinnerService.new(@game_prompt, @room).call

    winners = Answer.where(game_prompt: @game_prompt, won: true)
    assert_equal [ @answer1.id ], winners.pluck(:id)
    assert_equal @answer1, returned
  end

  test "no votes: the earliest answer wins" do
    winner = SelectWinnerService.new(@game_prompt, @room).call

    assert_equal @answer1, winner
    assert_equal [ @answer1.id ], Answer.where(game_prompt: @game_prompt, won: true).pluck(:id)
  end

  test "repeated calls return the same winner" do
    Vote.create!(user: @player1, answer: @answer2, game: @game, game_prompt: @game_prompt, vote_type: "player", rank: 1)
    Vote.create!(user: @player2, answer: @answer1, game: @game, game_prompt: @game_prompt, vote_type: "player", rank: 1)

    first = SelectWinnerService.new(@game_prompt, @room).call
    second = SelectWinnerService.new(@game_prompt, @room).call

    assert_equal first, second
    assert_equal 1, Answer.where(game_prompt: @game_prompt, won: true).count
  end

  test "concurrent selection keeps the winner saved first" do
    # Simulate a second request that saved a winner after this one checked
    # for an existing winner but before it wrote its own.
    Vote.create!(user: @player2, answer: @answer1, game: @game, game_prompt: @game_prompt, vote_type: "player", rank: 1)
    service = SelectWinnerService.new(@game_prompt, @room)
    checks = 0
    rival_id = @answer2.id
    original = service.method(:existing_winner)
    service.define_singleton_method(:existing_winner) do
      checks += 1
      if checks == 1
        Answer.where(id: rival_id).update_all(won: true)
        nil
      else
        original.call
      end
    end

    winner = service.call

    assert_equal @answer2, winner
    assert_equal [ @answer2.id ], Answer.where(game_prompt: @game_prompt, won: true).pluck(:id)
  end

  test "no answers and no creator: flags the missing winner instead of raising" do
    Answer.where(game_prompt: @game_prompt).destroy_all
    @creator.destroy!

    logged = capture_log { assert_nil SelectWinnerService.new(@game_prompt, @room).call }

    assert_match(/Missing winner/, logged)
    assert_not Answer.where(game_prompt: @game_prompt, won: true).exists?
  end

  test "creates default answer when no answers and no votes exist" do
    Answer.where(game_prompt: @game_prompt).destroy_all

    returned = SelectWinnerService.new(@game_prompt, @room).call

    winner = Answer.find_by(game_prompt: @game_prompt, won: true)
    assert_not_nil winner
    assert_equal winner, returned
    assert_equal Answer::DEFAULT_ANSWER, winner.text
    assert_equal @creator.id, winner.user_id
  end

  test "is idempotent -- does not change already-selected winner" do
    @answer1.update!(won: true)

    SelectWinnerService.new(@game_prompt, @room).call

    assert @answer1.reload.won?
    assert_not @answer2.reload.won?
    # Only one winner
    assert_equal 1, Answer.where(game_prompt: @game_prompt, won: true).count
  end

  test "turning smoothing off after winner selection stops the queued job" do
    @room.update!(smooth_answers: true)

    assert_enqueued_with(job: AnswerSmoothingJob, args: [ @answer1 ]) do
      SelectWinnerService.new(@game_prompt, @room).call
    end
    @room.update!(smooth_answers: false)
    AnswerSmoothingService.stub_any_instance(:call, "smoothed answer") do
      perform_enqueued_jobs(only: AnswerSmoothingJob)
    end

    assert_nil @answer1.reload.smoothed_text
  end

  test "enqueues AnswerSmoothingJob when smooth_answers is enabled" do
    @room.update!(smooth_answers: true)
    Vote.create!(user: @player1, answer: @answer2, game: @game, game_prompt: @game_prompt, vote_type: "player", rank: 1)

    assert_enqueued_with(job: AnswerSmoothingJob) do
      SelectWinnerService.new(@game_prompt, @room).call
    end
  end

  test "ignores audience votes when selecting winner" do
    audience_user = User.create!(name: "AudienceVoter", room: @room, role: User::AUDIENCE, avatar: User::AUDIENCE_AVATAR)

    # Audience gives stars to answer1, but player votes for answer2
    Vote.create!(user: audience_user, answer: @answer1, game: @game, game_prompt: @game_prompt, vote_type: "audience")
    Vote.create!(user: @player1, answer: @answer2, game: @game, game_prompt: @game_prompt, vote_type: "player", rank: 1)

    SelectWinnerService.new(@game_prompt, @room).call

    assert @answer2.reload.won?
    assert_not @answer1.reload.won?
  end

  private

  def capture_log
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = original
  end
end

# Separate connections make both calls observe no winner before either selects.
class SelectWinnerConcurrentTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  self.use_transactional_tests = false

  setup do
    @room = rooms(:one)
    @game = games(:one)
    @game_prompt = game_prompts(:one)
    @room.update!(status: RoomStatus::Voting, current_game: @game, smooth_answers: true)
    @game.update!(current_game_prompt: @game_prompt)
    Vote.where(game_prompt: @game_prompt).delete_all
    Answer.where(game_prompt: @game_prompt).delete_all
    @answer = Answer.create!(game_prompt: @game_prompt, game: @game, user: users(:one), text: "same winner")
    clear_enqueued_jobs
  end

  test "two concurrent selections of the same answer enqueue smoothing once" do
    checked = Queue.new
    connections = Queue.new
    release_second = Queue.new
    second = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        connections << ActiveRecord::Base.connection.object_id
        service = SelectWinnerService.new(GamePrompt.find(@game_prompt.id), Room.find(@room.id))
        original = service.method(:existing_winner)
        first_check = true
        service.define_singleton_method(:existing_winner) do
          result = original.call
          if first_check
            first_check = false
            checked << true
            release_second.pop
          end
          result
        end
        service.call
      end
    end

    first = nil
    begin
      Timeout.timeout(10) { checked.pop }
      first = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          connections << ActiveRecord::Base.connection.object_id
          SelectWinnerService.new(GamePrompt.find(@game_prompt.id), Room.find(@room.id)).call
        end
      end
      assert_equal @answer.id, Timeout.timeout(10) { first.value.id }
    ensure
      release_second << true
    end

    assert_equal @answer.id, Timeout.timeout(10) { second.value.id }
    assert_equal 2, [ connections.pop, connections.pop ].uniq.size
    assert_equal [ @answer.id ], Answer.where(game_prompt: @game_prompt, won: true).pluck(:id)
    assert_equal 1, enqueued_jobs.count { |job| job[:job] == AnswerSmoothingJob }
  end
end
