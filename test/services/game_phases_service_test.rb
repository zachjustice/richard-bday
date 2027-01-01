# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class GamePhasesServiceTest < ActiveSupport::TestCase
  setup do
    suffix = SecureRandom.hex(4)

    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_action_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_append_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_remove_to) { |*| }

    @room = Room.create!(code: "gp#{suffix}", status: RoomStatus::Answering, voting_style: "vote_once")
    @story = Story.create!(title: "GP #{suffix}", text: "test", original_text: "test", published: true)
    @game = Game.create!(story: @story, room: @room)
    @blank = Blank.create!(story: @story, tags: "noun")
    @editor = Editor.create!(username: "gp#{suffix}", email: "gp#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @prompt = Prompt.create!(description: "GP prompt #{suffix}", tags: "noun", creator: @editor)
    @game_prompt = GamePrompt.create!(game: @game, prompt: @prompt, blank: @blank, order: 0)

    @room.update!(current_game: @game)
    @game.update!(current_game_prompt: @game_prompt)
    @creator = User.create!(name: "Creator#{suffix}", room: @room, role: User::CREATOR)
  end

  test "cancel_scheduled_job returns early when job_id is nil" do
    service = GamePhasesService.new(@room)

    # Should not raise any errors when job_id is nil
    assert_nothing_raised do
      service.send(:cancel_scheduled_job, nil)
    end
  end

  test "cancel_scheduled_job returns early when job_id is blank string" do
    service = GamePhasesService.new(@room)

    # Should not raise any errors when job_id is blank
    assert_nothing_raised do
      service.send(:cancel_scheduled_job, "")
    end
  end

  test "cancel_scheduled_job handles missing SolidQueue gracefully" do
    service = GamePhasesService.new(@room)

    # Even with a valid-looking job_id, should not raise if SolidQueue tables don't exist
    assert_nothing_raised do
      service.send(:cancel_scheduled_job, "some-fake-job-id")
    end
  end

  test "move_to_voting publishes the voting deadline instead of the answering deadline" do
    freeze_time do
      @game.update!(next_game_phase_time: 3.minutes.from_now)
      @room.update!(time_to_vote_seconds: 120)
      service = GamePhasesService.new(@room)
      published_deadline = nil
      service.define_singleton_method(:update_room_status_view) do |_partial, data|
        published_deadline = data.fetch(:room).current_game.next_game_phase_time
      end

      service.move_to_voting(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)

      assert_equal 2.minutes.from_now + GameConstants::COUNTDOWN_FORGIVENESS_SECONDS, published_deadline
    end
  end

  test "move_to_voting attempts to cancel answering timer job" do
    @game.update!(answering_timer_job_id: "test-answering-job-id")

    service = GamePhasesService.new(@room)

    # Track if cancel_scheduled_job was called with the correct job_id
    called_with = nil
    service.define_singleton_method(:cancel_scheduled_job) do |job_id|
      called_with = job_id
    end

    # Stub broadcast methods to avoid ActionCable errors in test
    service.define_singleton_method(:update_room_status_view) { |*| }

    service.move_to_voting(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)

    assert_equal "test-answering-job-id", called_with
  end

  test "move_to_voting finalizes players who have no one else's answer to choose" do
    alone = User.create!(name: "Alone#{SecureRandom.hex(4)}", room: @room, role: User::PLAYER, status: UserStatus::Answered)
    chooser = User.create!(name: "Chooser#{SecureRandom.hex(4)}", room: @room, role: User::PLAYER, status: UserStatus::Answering)
    Answer.insert_all!([ { user_id: alone.id, game_id: @game.id, game_prompt_id: @game_prompt.id, text: "only", created_at: Time.current, updated_at: Time.current } ])
    service = GamePhasesService.new(@room)
    service.define_singleton_method(:update_room_status_view) { |*| }

    assert service.move_to_voting(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)

    assert_equal UserStatus::Voted, alone.reload.status
    assert_equal UserStatus::Voting, chooser.reload.status
    assert_equal RoomStatus::Voting, @room.reload.status
  end

  test "move_to_voting goes straight to results when no player has a choice" do
    User.create!(name: "Nobody#{SecureRandom.hex(4)}", room: @room, role: User::PLAYER, status: UserStatus::Answering)
    service = GamePhasesService.new(@room)
    service.define_singleton_method(:update_room_status_view) { |*| }

    assert service.move_to_voting(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)

    assert_equal RoomStatus::Results, @room.reload.status
    assert Answer.where(game_prompt: @game_prompt, won: true).exists?
  end

  test "move_to_results attempts to cancel voting timer job" do
    @room.update!(status: RoomStatus::Voting)
    @game.update!(voting_timer_job_id: "test-voting-job-id")

    service = GamePhasesService.new(@room)

    # Track if cancel_scheduled_job was called with the correct job_id
    called_with = nil
    service.define_singleton_method(:cancel_scheduled_job) do |job_id|
      called_with = job_id
    end

    # Stub broadcast methods to avoid ActionCable errors in test
    service.define_singleton_method(:update_room_status_view) { |*| }

    service.move_to_results(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)

    assert_equal "test-voting-job-id", called_with
  end

  test "move_to_voting leaves a room that already left Answering untouched" do
    @room.update!(status: RoomStatus::Voting)
    @game.update!(voting_timer_job_id: "existing-voting-job")

    assert_not GamePhasesService.new(@room).move_to_voting(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)

    assert_equal RoomStatus::Voting, @room.reload.status
    assert_equal "existing-voting-job", @game.reload.voting_timer_job_id
  end

  test "move_to_voting runs only once when two triggers race" do
    first = GamePhasesService.new(Room.find(@room.id))
    second = GamePhasesService.new(Room.find(@room.id))
    [ first, second ].each { |s| s.define_singleton_method(:update_room_status_view) { |*| } }

    assert first.move_to_voting(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)
    assert_not second.move_to_voting(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)
    assert_equal RoomStatus::Voting, @room.reload.status
  end

  test "move_to_results leaves a room that already left Voting untouched" do
    @room.update!(status: RoomStatus::Answering)

    assert_not GamePhasesService.new(@room).move_to_results(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)

    assert_equal RoomStatus::Answering, @room.reload.status
  end

  test "transitions reject a different expected game even when the prompt matches" do
    service = GamePhasesService.new(@room)
    wrong_game_id = @game.id + 1_000_000

    assert_not service.move_to_voting(expected_game_id: wrong_game_id, expected_game_prompt_id: @game_prompt.id)
    assert_equal RoomStatus::Answering, @room.reload.status

    @room.update!(status: RoomStatus::Voting)
    assert_not service.move_to_results(expected_game_id: wrong_game_id, expected_game_prompt_id: @game_prompt.id)
    assert_equal RoomStatus::Voting, @room.reload.status
    assert_not Answer.where(game_prompt: @game_prompt, won: true).exists?
  end

  test "old answering job cannot advance the next round after its initial check" do
    next_blank = Blank.create!(story: @story, tags: "verb")
    next_prompt = Prompt.create!(description: "Next #{SecureRandom.hex(4)}", tags: "verb", creator: @editor)
    next_game_prompt = GamePrompt.create!(game: @game, prompt: next_prompt, blank: next_blank, order: 1)
    old_game_prompt_id = @game_prompt.id
    service = GamePhasesService.new(@room)

    GamePhasesService.stub(:new, proc { |_room|
      @game.update!(current_game_prompt: next_game_prompt)
      service
    }) do
      AnsweringTimesUpJob.perform_now(@room, old_game_prompt_id, @game.id)
    end

    assert_equal RoomStatus::Answering, @room.reload.status
    assert_equal next_game_prompt.id, @game.reload.current_game_prompt_id
  end

  test "old voting job cannot select a winner or advance the next round" do
    @room.update!(status: RoomStatus::Voting)
    next_blank = Blank.create!(story: @story, tags: "verb")
    next_prompt = Prompt.create!(description: "Next #{SecureRandom.hex(4)}", tags: "verb", creator: @editor)
    next_game_prompt = GamePrompt.create!(game: @game, prompt: next_prompt, blank: next_blank, order: 1)
    old_game_prompt_id = @game_prompt.id
    service = GamePhasesService.new(@room)

    GamePhasesService.stub(:new, proc { |_room|
      @game.update!(current_game_prompt: next_game_prompt)
      service
    }) do
      VotingTimesUpJob.perform_now(@room, old_game_prompt_id, @game.id)
    end

    assert_equal RoomStatus::Voting, @room.reload.status
    assert_equal next_game_prompt.id, @game.reload.current_game_prompt_id
    assert_not Answer.where(game_prompt: [ @game_prompt, next_game_prompt ], won: true).exists?
  end

  test "failed voting transition preserves answering timer" do
    @game.update!(answering_timer_job_id: "answering-timer")
    service = GamePhasesService.new(@room)
    cancelled = []
    service.define_singleton_method(:cancel_scheduled_job) { |job_id| cancelled << job_id }

    assert_raises(RuntimeError) do
      VotingTimesUpJob.stub(:new, proc { raise "scheduling failed" }) do
        service.move_to_voting(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)
      end
    end

    assert_equal RoomStatus::Answering, @room.reload.status
    assert_equal [], cancelled
    assert_equal "answering-timer", @game.reload.answering_timer_job_id
  end

  test "failed results transition preserves voting timer" do
    @room.update!(status: RoomStatus::Voting)
    @game.update!(voting_timer_job_id: "voting-timer")
    service = GamePhasesService.new(@room)
    cancelled = []
    service.define_singleton_method(:cancel_scheduled_job) { |job_id| cancelled << job_id }

    assert_raises(RuntimeError) do
      SelectWinnerService.stub(:new, proc { raise "selection failed" }) do
        service.move_to_results(expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id)
      end
    end

    assert_equal RoomStatus::Voting, @room.reload.status
    assert_equal [], cancelled
    assert_equal "voting-timer", @game.reload.voting_timer_job_id
  end

  test "broadcast_avatar_accolades broadcasts replace_to for each player" do
    suffix = SecureRandom.hex(4)
    user_a = User.create!(name: "PA#{suffix}", room: @room, role: User::PLAYER)
    user_b = User.create!(name: "PB#{suffix}", room: @room, role: User::PLAYER)
    User.create!(name: "AUD#{suffix}", room: @room, role: User::AUDIENCE)

    calls = []
    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) do |stream, **opts|
      calls << { stream: stream, target: opts[:target], locals: opts[:locals] }
    end

    GamePhasesService.new(@room).broadcast_avatar_accolades

    targets = calls.map { |c| c[:target] }
    assert_includes targets, "waiting_room_user_#{user_a.id}"
    assert_includes targets, "waiting_room_user_#{user_b.id}"
    assert_equal 2, calls.length, "should only broadcast for players"
    calls.each { |c| assert_equal "rooms:#{@room.id}:avatar-status", c[:stream] }
  end
end
