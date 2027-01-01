require "test_helper"
require "minitest/mock"

class AudienceVoteServiceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  def setup
    suffix = SecureRandom.hex(4)

    # Stub broadcasts to prevent ActionCable errors from after_commit callbacks
    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_action_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_append_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_remove_to) { |*| }

    @room = Room.create!(code: "av#{suffix}", status: RoomStatus::Voting, voting_style: "vote_once")
    @story = Story.create!(title: "AV #{suffix}", text: "test", original_text: "test", published: true)
    @game = Game.create!(story: @story, room: @room)
    @editor = Editor.create!(username: "av#{suffix}", email: "av#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @blank = Blank.create!(story: @story, tags: "noun")
    @prompt = Prompt.create!(description: "AV prompt #{suffix}", tags: "noun", creator: @editor)
    @game_prompt = GamePrompt.create!(game: @game, prompt: @prompt, blank: @blank, order: 0)
    @room.update!(current_game: @game)
    @game.update!(current_game_prompt: @game_prompt)

    @player1 = User.create!(name: "P1#{suffix}", room: @room, role: User::PLAYER)
    @player2 = User.create!(name: "P2#{suffix}", room: @room, role: User::PLAYER)
    @audience = User.create!(name: "A#{suffix}", room: @room, role: User::AUDIENCE)

    @answer1 = Answer.create!(game_prompt: @game_prompt, game: @game, user: @player1, text: "answer1")
    @answer2 = Answer.create!(game_prompt: @game_prompt, game: @game, user: @player2, text: "answer2")
  end

  test "valid submission creates votes and returns success" do
    kudos = { @answer1.id.to_s => "3", @answer2.id.to_s => "2" }

    result = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: kudos, room: @room
    ).call

    assert_kind_of AudienceVoteService::Success, result
    assert_equal 5, Vote.where(user: @audience, game_prompt: @game_prompt).count
    assert_equal 3, Vote.where(user: @audience, answer: @answer1).count
    assert_equal 2, Vote.where(user: @audience, answer: @answer2).count
  end

  test "accepts ActionController::Parameters as kudos_params" do
    kudos = ActionController::Parameters.new(@answer1.id.to_s => "2", @answer2.id.to_s => "1")

    result = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: kudos, room: @room
    ).call

    assert_kind_of AudienceVoteService::Success, result
    assert_equal 3, Vote.where(user: @audience, game_prompt: @game_prompt).count
  end

  test "invalid params returns failure" do
    result = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: "not_a_hash", room: @room
    ).call

    assert_kind_of AudienceVoteService::Failure, result
    assert_nil result.error
  end

  test "duplicate submission returns already counted message" do
    kudos = { @answer1.id.to_s => "3" }

    first = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: kudos, room: @room
    ).call
    assert_kind_of AudienceVoteService::Success, first

    second = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: kudos, room: @room
    ).call
    assert_kind_of AudienceVoteService::Failure, second
    assert_equal "Your kudos for this round were already counted!", second.error
  end

  test "kudos values are clamped to max" do
    kudos = { @answer1.id.to_s => "10" }

    result = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: kudos, room: @room
    ).call

    assert_kind_of AudienceVoteService::Success, result
    assert_equal Vote::MAX_AUDIENCE_KUDOS, Vote.where(user: @audience, game_prompt: @game_prompt).count
  end

  test "total kudos exceeding max returns failure" do
    kudos = {
      @answer1.id.to_s => Vote::MAX_AUDIENCE_KUDOS.to_s,
      @answer2.id.to_s => "1"
    }

    result = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: kudos, room: @room
    ).call

    assert_kind_of AudienceVoteService::Failure, result
  end

  test "zero total kudos returns failure" do
    kudos = { @answer1.id.to_s => "0", @answer2.id.to_s => "0" }

    result = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: kudos, room: @room
    ).call

    assert_kind_of AudienceVoteService::Failure, result
  end

  test "invalid answer ids returns failure" do
    kudos = { "999999" => "3" }

    result = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: kudos, room: @room
    ).call

    assert_kind_of AudienceVoteService::Failure, result
  end

  test "invalid game_prompt_id returns failure" do
    kudos = { @answer1.id.to_s => "3" }

    result = AudienceVoteService.new(
      user: @audience, game_prompt_id: 999999,
      kudos_params: kudos, room: @room
    ).call

    assert_kind_of AudienceVoteService::Failure, result
  end

  test "DB failure in create_votes rolls back transaction, allowing retry" do
    kudos = { @answer1.id.to_s => "3" }

    # First call: force a DB failure inside the transaction
    Vote.stub(:create!, ->(*) { raise ActiveRecord::RecordInvalid.new(Vote.new) }) do
      result = AudienceVoteService.new(
        user: @audience, game_prompt_id: @game_prompt.id,
        kudos_params: kudos, room: @room
      ).call

      assert_kind_of AudienceVoteService::Failure, result
    end

    # Retry should succeed because the transaction rolled back
    result = AudienceVoteService.new(
      user: @audience, game_prompt_id: @game_prompt.id,
      kudos_params: kudos, room: @room
    ).call

    assert_kind_of AudienceVoteService::Success, result
    assert_equal 3, Vote.where(user: @audience, game_prompt: @game_prompt).count
  end

  test "failed kudos are retryable and repeated retries count at most five kudos once" do
    kudos = { @answer1.id.to_s => "3", @answer2.id.to_s => "2" }
    build = -> { AudienceVoteService.new(user: @audience, game_prompt_id: @game_prompt.id, kudos_params: kudos, room: @room) }

    Vote.stub(:create!, ->(*) { raise ActiveRecord::StatementInvalid, "database is locked" }) do
      failed = build.call.call
      assert_kind_of AudienceVoteService::Failure, failed
      assert failed.retryable
      refute failed.already_counted
      assert_equal AudienceVoteService::RETRY_MESSAGE, failed.error
    end
    assert_equal 0, Vote.where(user: @audience, game_prompt: @game_prompt).count

    assert_kind_of AudienceVoteService::Success, build.call.call

    3.times do
      repeat = build.call.call
      assert_kind_of AudienceVoteService::Failure, repeat
      assert repeat.already_counted
      refute repeat.retryable
    end

    assert_equal Vote::MAX_AUDIENCE_KUDOS, Vote.where(user: @audience, game_prompt: @game_prompt).count
  end

  test "audience kudos never change player scores or statuses" do
    player_vote = Vote.create!(answer: @answer1, user: @player2, game: @game, game_prompt: @game_prompt, vote_type: "player")
    @player1.update!(status: UserStatus::Voting)
    @room.update!(status: RoomStatus::Results)
    before = RoomStatusService.new(@room).call[:points_by_answer]

    perform_enqueued_jobs do
      AudienceVoteService.new(
        user: @audience, game_prompt_id: @game_prompt.id,
        kudos_params: { @answer2.id.to_s => "5" }, room: @room
      ).call
    end

    assert_equal 5, Vote.by_audience.where(user: @audience).count
    assert Vote.by_audience.where(user: @audience).all? { |v| v.points.zero? }
    assert_equal before, RoomStatusService.new(@room).call[:points_by_answer]
    assert_equal [ player_vote.id ], Vote.by_players.where(game_prompt: @game_prompt).pluck(:id)
    assert_equal UserStatus::Voting, @player1.reload.status
  end
end
