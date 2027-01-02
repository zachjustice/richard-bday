require "test_helper"

class DevPhaseSimulatorServiceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  def setup
    suffix = SecureRandom.hex(4)

    # Stub broadcasts to prevent ActionCable errors from after_commit callbacks
    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_action_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_append_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_remove_to) { |*| }

    @room = Room.create!(code: "dp#{suffix}", status: RoomStatus::Answering)
    @story = Story.create!(title: "DP #{suffix}", text: "test", original_text: "test", published: true)
    @game = Game.create!(story: @story, room: @room)
    @editor = Editor.create!(username: "dp#{suffix}", email: "dp#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @blank = Blank.create!(story: @story, tags: "noun")
    @prompt = Prompt.create!(description: "DP prompt #{suffix}", tags: "noun", creator: @editor)
    @game_prompt = GamePrompt.create!(game: @game, prompt: @prompt, blank: @blank, order: 0)
    @room.update!(current_game: @game)
    @game.update!(current_game_prompt: @game_prompt)
  end

  test "WaitingRoom target sets room status to WaitingRoom and clears current_game" do
    result = DevPhaseSimulatorService.new(
      room: @room, target_status: RoomStatus::WaitingRoom
    ).call

    assert_kind_of DevPhaseSimulatorService::Success, result
    @room.reload
    assert_equal RoomStatus::WaitingRoom, @room.status
    assert_nil @room.current_game_id
  end

  test "WaitingRoom target clears game.current_game_prompt and flags dev_seeded" do
    DevPhaseSimulatorService.new(
      room: @room, target_status: RoomStatus::WaitingRoom
    ).call

    @game.reload
    assert_nil @game.current_game_prompt_id
    assert @game.dev_seeded, "expected dev_seeded to be true"
  end

  test "StorySelection target sets room status to StorySelection and clears current_game" do
    result = DevPhaseSimulatorService.new(
      room: @room, target_status: RoomStatus::StorySelection
    ).call

    assert_kind_of DevPhaseSimulatorService::Success, result
    @room.reload
    assert_equal RoomStatus::StorySelection, @room.status
    assert_nil @room.current_game_id
  end

  test "is a no-op when room.status already equals target_status" do
    @room.update!(status: RoomStatus::WaitingRoom)
    original_current_game_id = @room.current_game_id

    result = DevPhaseSimulatorService.new(
      room: @room, target_status: RoomStatus::WaitingRoom
    ).call

    assert_kind_of DevPhaseSimulatorService::Success, result
    @room.reload
    assert_equal RoomStatus::WaitingRoom, @room.status
    # current_game intentionally not cleared because seeding was skipped
    assert_equal original_current_game_id, @room.current_game_id
  end

  test "unsupported target_status returns Failure" do
    result = DevPhaseSimulatorService.new(
      room: @room, target_status: "NotARealPhase"
    ).call

    assert_kind_of DevPhaseSimulatorService::Failure, result
    assert_match(/Unsupported target_status/, result.error)
  end

  test "seeds additional players when player_count exceeds current count" do
    User.create!(room: @room, name: "Existing", role: User::PLAYER)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::WaitingRoom,
      player_count: 4
    ).call

    assert_equal 4, User.players.where(room: @room).count
  end

  test "seeds additional audience when audience_count exceeds current count" do
    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::StorySelection,
      audience_count: 3
    ).call

    assert_equal 3, User.audience.where(room: @room).count
  end

  test "does not remove users when counts are below current" do
    3.times { |i| User.create!(room: @room, name: "Existing#{i}", role: User::PLAYER) }

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::WaitingRoom,
      player_count: 1
    ).call

    assert_equal 3, User.players.where(room: @room).count
  end

  test "Answering target seeds a fresh game on the first published story by title" do
    suffix = SecureRandom.hex(4)
    early_story = Story.create!(title: "A first #{suffix}", text: "{#{@blank.id}}", original_text: "_", published: true)
    early_blank = Blank.create!(story: early_story, tags: "noun")
    early_story.update!(text: "{#{early_blank.id}}")
    StoryPrompt.create!(story: early_story, blank: early_blank, prompt: @prompt)

    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    result = DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Answering,
      player_count: 2
    ).call

    assert_kind_of DevPhaseSimulatorService::Success, result
    @room.reload
    assert_equal RoomStatus::Answering, @room.status
    assert_not_nil @room.current_game
    assert @room.current_game.dev_seeded, "expected game.dev_seeded to be true"
    assert_equal early_story.id, @room.current_game.story_id
    assert_not_nil @room.current_game.current_game_prompt_id
    assert_equal 0, @room.current_game.current_game_prompt.order
    assert_equal 1, GamePrompt.where(game_id: @room.current_game.id).count
  end

  test "Answering target raises when no published stories exist" do
    Story.where(published: true).update_all(published: false)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    err = assert_raises(RuntimeError) do
      DevPhaseSimulatorService.new(
        room: @room,
        target_status: RoomStatus::Answering,
        player_count: 1
      ).call
    end
    assert_match(/no published stories/i, err.message)
  end

  test "Answering target defaults player_count to User::MAX_PLAYERS" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Answering
    ).call

    assert_equal User::MAX_PLAYERS, User.players.where(room: @room).count
  end

  test "Answering target trims fake players when count exceeds target" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Answering,
      player_count: 5
    ).call

    assert_equal 5, User.players.where(room: @room).count

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Answering,
      player_count: 2
    ).call

    assert_equal 2, User.players.where(room: @room).count
  end

  test "Answering target never trims real players (with sessions or discord_id)" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    real_web = User.create!(room: @room, name: "RealWeb", role: User::PLAYER)
    Session.create!(user: real_web, ip_address: "127.0.0.1", user_agent: "test")
    real_discord = User.create!(room: @room, name: "RealDiscord", role: User::PLAYER, discord_id: "12345")

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Answering,
      player_count: 5
    ).call
    assert_equal 5, User.players.where(room: @room).count

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Answering,
      player_count: 2
    ).call

    remaining_ids = User.players.where(room: @room).pluck(:id)
    assert_includes remaining_ids, real_web.id
    assert_includes remaining_ids, real_discord.id
  end

  test "Answering target is idempotent when room already at dev-seeded Answering" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Answering,
      player_count: 2
    ).call
    first_game_id = @room.reload.current_game_id

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Answering,
      player_count: 2
    ).call

    assert_equal first_game_id, @room.reload.current_game_id
  end

  test "Answering target does not enqueue AnsweringTimesUpJob" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    assert_no_enqueued_jobs only: AnsweringTimesUpJob do
      DevPhaseSimulatorService.new(
        room: @room,
        target_status: RoomStatus::Answering,
        player_count: 1
      ).call
    end
  end

  test "Voting target creates an Answer for every player on current game prompt" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Voting,
      player_count: 3
    ).call

    @room.reload
    assert_equal RoomStatus::Voting, @room.status
    assert @room.current_game.dev_seeded, "expected current_game.dev_seeded to be true"
    game_prompt = @room.current_game.current_game_prompt
    player_ids = User.players.where(room: @room).pluck(:id)
    assert_equal 3, player_ids.count
    assert_equal player_ids.sort,
                 Answer.where(game_prompt_id: game_prompt.id, game_id: @room.current_game_id).pluck(:user_id).sort
  end

  test "Voting target answer text matches Faker convention and stays within Answer::ANSWER_MAX_LENGTH" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Voting,
      player_count: 4
    ).call

    answers = Answer.where(game_id: @room.reload.current_game_id)
    assert answers.any?
    answers.each do |answer|
      assert_not_includes answer.text, "."
      assert answer.text.length <= Answer::ANSWER_MAX_LENGTH
      assert answer.text.length > 0
    end
  end

  test "Voting target does not enqueue VotingTimesUpJob" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    assert_no_enqueued_jobs only: VotingTimesUpJob do
      DevPhaseSimulatorService.new(
        room: @room,
        target_status: RoomStatus::Voting,
        player_count: 2
      ).call
    end
  end

  test "Voting target leaves next_game_phase_time nil so countdown is suppressed" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Voting,
      player_count: 1
    ).call

    assert_nil @room.reload.current_game.next_game_phase_time
  end

  test "Voting target is idempotent when room already at dev-seeded Voting with answers" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Voting,
      player_count: 2
    ).call
    first_game_id = @room.reload.current_game_id
    first_answer_ids = Answer.where(game_id: first_game_id).pluck(:id).sort

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Voting,
      player_count: 2
    ).call

    assert_equal first_game_id, @room.reload.current_game_id
    assert_equal first_answer_ids, Answer.where(game_id: first_game_id).pluck(:id).sort
  end

  test "Voting target sets all players to UserStatus::Voting" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Voting,
      player_count: 3
    ).call

    statuses = User.players.where(room: @room).pluck(:status).uniq
    assert_equal [ UserStatus::Voting ], statuses
  end

  test "Results target seeds Voting preconditions, votes, and marks a winner (vote_once)" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "vote_once")

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 3,
      audience_count: 2
    ).call

    @room.reload
    assert_equal RoomStatus::Results, @room.status
    assert @room.current_game.dev_seeded?
    game_prompt = @room.current_game.current_game_prompt

    # Every player has at least one player-vote
    player_ids = User.players.where(room: @room).pluck(:id)
    voted_ids = Vote.by_players.where(game_prompt_id: game_prompt.id).pluck(:user_id).uniq.sort
    assert_equal player_ids.sort, voted_ids

    # vote_once: 1 vote per player, rank is nil
    Vote.by_players.where(game_prompt_id: game_prompt.id).each do |v|
      assert_nil v.rank
    end
    assert_equal 3, Vote.by_players.where(game_prompt_id: game_prompt.id).count

    # A winner is selected
    assert Answer.exists?(game_prompt_id: game_prompt.id, won: true)

    # Players marked Voted
    assert_equal [ UserStatus::Voted ], User.players.where(room: @room).pluck(:status).uniq
  end

  test "Results target creates ranked votes per player (ranked_top_3)" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "ranked_top_3")

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 4,
      audience_count: 0
    ).call

    @room.reload
    game_prompt = @room.current_game.current_game_prompt

    # Each player should have up to max_ranks (3) votes with distinct ranks 1..3
    User.players.where(room: @room).find_each do |player|
      ranks = Vote.by_players.where(game_prompt_id: game_prompt.id, user_id: player.id).pluck(:rank).sort
      assert_equal [ 1, 2, 3 ], ranks, "player #{player.id} should have ranks 1,2,3"
    end

    # A winner is selected
    assert Answer.exists?(game_prompt_id: game_prompt.id, won: true)
  end

  test "Results target defaults audience_count to User::MAX_AUDIENCE" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 2
    ).call

    assert_equal User::MAX_AUDIENCE, User.audience.where(room: @room).count
  end

  test "Results target seeds audience and creates audience star votes" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 2,
      audience_count: 3
    ).call

    @room.reload
    assert_equal 3, User.audience.where(room: @room).count

    game_prompt = @room.current_game.current_game_prompt
    audience_votes = Vote.by_audience.where(game_prompt_id: game_prompt.id)
    assert audience_votes.any?, "expected at least one audience vote"

    # Every audience member gave between 1 and MAX_AUDIENCE_KUDOS total stars
    User.audience.where(room: @room).find_each do |aud|
      count = audience_votes.where(user_id: aud.id).count
      assert count.between?(1, Vote::MAX_AUDIENCE_KUDOS),
        "audience #{aud.id} should have 1..#{Vote::MAX_AUDIENCE_KUDOS} stars (got #{count})"
    end
  end

  test "Results target trims fake audience members when count is below current" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    # Seed once with 5 audience
    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 2,
      audience_count: 5
    ).call
    assert_equal 5, User.audience.where(room: @room).count

    # Re-seed with 2 audience — trim should kick in
    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 2,
      audience_count: 2
    ).call

    assert_equal 2, User.audience.where(room: @room).count
  end

  test "Results target never trims real audience (sessions or discord_id)" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    real_web = User.create!(room: @room, name: "RealWebAud", role: User::AUDIENCE)
    Session.create!(user: real_web, ip_address: "127.0.0.1", user_agent: "test")
    real_discord = User.create!(room: @room, name: "RealDiscordAud", role: User::AUDIENCE, discord_id: "99999")

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 2,
      audience_count: 5
    ).call

    # Trim back down to 2 — but the 2 real audience members must survive
    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 2,
      audience_count: 2
    ).call

    remaining_ids = User.audience.where(room: @room).pluck(:id)
    assert_includes remaining_ids, real_web.id
    assert_includes remaining_ids, real_discord.id
  end

  test "Results target is idempotent when room already at dev-seeded Results with winner" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 2,
      audience_count: 1
    ).call
    first_game_id = @room.reload.current_game_id
    first_vote_ids = Vote.where(game_id: first_game_id).pluck(:id).sort
    first_winner_id = Answer.find_by(game_id: first_game_id, won: true).id

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Results,
      player_count: 2,
      audience_count: 1
    ).call

    assert_equal first_game_id, @room.reload.current_game_id
    assert_equal first_vote_ids, Vote.where(game_id: first_game_id).pluck(:id).sort
    assert_equal first_winner_id, Answer.find_by(game_id: first_game_id, won: true).id
  end

  # Helper to set up a multi-prompt published story usable by Final/Credits tests.
  def setup_multi_prompt_story(num_blanks: 3)
    suffix = SecureRandom.hex(4)
    blanks_text = (1..num_blanks).map { |i| "blank#{i} {b#{i}}" }.join(" ")
    multi_story = Story.create!(
      title: "A multi #{suffix}",
      text: "placeholder",
      original_text: blanks_text,
      published: true
    )
    blanks = []
    num_blanks.times do |i|
      b = Blank.create!(story: multi_story, tags: "tag#{i}")
      blanks << b
      prompt = Prompt.create!(description: "p#{i}-#{suffix}", tags: "tag#{i}", creator: @editor)
      StoryPrompt.create!(story: multi_story, blank: b, prompt: prompt)
    end
    multi_story.update!(text: blanks.map { |b| "{#{b.id}}" }.join(" "))
    # Make sure this story is selected first (earliest by title)
    Story.where.not(id: multi_story.id).update_all(published: false)
    multi_story
  end

  test "FinalResults target seeds answers, votes, and a winner for every GamePrompt" do
    setup_multi_prompt_story(num_blanks: 3)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "vote_once")

    result = DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::FinalResults,
      player_count: 3,
      audience_count: 2
    ).call

    assert_kind_of DevPhaseSimulatorService::Success, result
    @room.reload
    assert_equal RoomStatus::FinalResults, @room.status
    assert @room.current_game.dev_seeded?

    game = @room.current_game
    prompts = GamePrompt.where(game_id: game.id)
    assert_equal 3, prompts.count

    prompts.each do |gp|
      answers = Answer.where(game_prompt_id: gp.id, game_id: game.id)
      assert_equal 3, answers.count, "prompt #{gp.id} should have one answer per player"
      assert answers.where(won: true).exists?, "prompt #{gp.id} should have a winner"
      assert Vote.by_players.where(game_prompt_id: gp.id).exists?, "prompt #{gp.id} should have player votes"
      assert Vote.by_audience.where(game_prompt_id: gp.id).exists?, "prompt #{gp.id} should have audience votes"
    end

    assert_equal [ UserStatus::Voted ], User.players.where(room: @room).pluck(:status).uniq
  end

  test "FinalResults makes FinalStoryService return non-empty data" do
    setup_multi_prompt_story(num_blanks: 2)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::FinalResults,
      player_count: 2,
      audience_count: 1
    ).call

    data = FinalStoryService.new(@room.reload.current_game).call
    assert data[:story_text].present?
    assert_equal 2, data[:blank_id_to_answer_text].size
  end

  test "FinalResults is idempotent on re-call" do
    setup_multi_prompt_story(num_blanks: 2)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::FinalResults,
      player_count: 2,
      audience_count: 1
    ).call
    first_game_id = @room.reload.current_game_id
    first_winner_ids = Answer.where(game_id: first_game_id, won: true).pluck(:id).sort

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::FinalResults,
      player_count: 2,
      audience_count: 1
    ).call

    assert_equal first_game_id, @room.reload.current_game_id
    assert_equal first_winner_ids, Answer.where(game_id: first_game_id, won: true).pluck(:id).sort
  end

  test "Credits target seeds full game and sets status to Credits" do
    setup_multi_prompt_story(num_blanks: 2)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "vote_once")

    result = DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Credits,
      player_count: 3,
      audience_count: 2
    ).call

    assert_kind_of DevPhaseSimulatorService::Success, result
    @room.reload
    assert_equal RoomStatus::Credits, @room.status
    assert @room.current_game.dev_seeded?

    game = @room.current_game
    GamePrompt.where(game_id: game.id).find_each do |gp|
      assert Answer.where(game_prompt_id: gp.id, won: true).exists?, "prompt #{gp.id} should have winner"
    end
  end

  test "Credits makes CreditsService return non-empty podium and audience_favorite" do
    setup_multi_prompt_story(num_blanks: 2)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    DevPhaseSimulatorService.new(
      room: @room,
      target_status: RoomStatus::Credits,
      player_count: 3,
      audience_count: 3
    ).call

    data = CreditsService.new(@room.reload.current_game).call
    assert data[:podium].any?, "podium should have at least one entry"
    assert data[:audience_favorite].present?, "audience_favorite should be set"
  end

  # --- Issue #99: roster changes reconcile simulated phases ---

  def simulate(status, players:, audience: 0)
    DevPhaseSimulatorService.new(
      room: @room, target_status: status, player_count: players, audience_count: audience
    ).call
  end

  def assert_round_consistent(game_prompt)
    player_ids = User.players.where(room: @room).pluck(:id).sort
    audience_ids = User.audience.where(room: @room).pluck(:id).sort
    answers = Answer.where(game_prompt_id: game_prompt.id)
    assert_equal player_ids, answers.pluck(:user_id).sort, "one answer per current player"
    assert_equal player_ids, Vote.by_players.where(game_prompt_id: game_prompt.id).distinct.pluck(:user_id).sort,
      "every current player voted and nobody else"
    assert_equal audience_ids, Vote.by_audience.where(game_prompt_id: game_prompt.id).distinct.pluck(:user_id).sort,
      "every current audience member voted and nobody else"
    Vote.by_players.where(game_prompt_id: game_prompt.id).includes(:answer).find_each do |vote|
      assert_not_equal vote.user_id, vote.answer.user_id, "players never vote for themselves"
    end

    winners = answers.where(won: true).to_a
    assert_equal 1, winners.size, "exactly one winner"
    expected = RoundRanking.rank_answers(
      answers.to_a, RoundRanking.points_by_answer(Vote.by_players.where(game_prompt_id: game_prompt.id))
    ).first
    assert_equal expected.id, winners.first.id, "winner matches the current ballots"
  end

  def snapshot(game_id)
    {
      game: @room.reload.current_game_id,
      answers: Answer.where(game_id: game_id).order(:id).pluck(:id, :text, :won),
      votes: Vote.where(game_id: game_id).order(:id).pluck(:id, :user_id, :answer_id, :rank),
      statuses: User.where(room: @room).order(:id).pluck(:id, :status)
    }
  end

  test "Results reconciles answers, ballots and winner when players are added" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "ranked_top_3")

    simulate(RoomStatus::Results, players: 2, audience: 1)
    game_id = @room.reload.current_game_id

    simulate(RoomStatus::Results, players: 5, audience: 3)

    @room.reload
    assert_equal game_id, @room.current_game_id
    assert_equal 5, User.players.where(room: @room).count
    assert_round_consistent(@room.current_game.current_game_prompt)
    assert_equal [ UserStatus::Voted ], User.players.where(room: @room).pluck(:status).uniq
  end

  test "Results reconciles answers, ballots and winner when players are trimmed" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    simulate(RoomStatus::Results, players: 5, audience: 3)
    simulate(RoomStatus::Results, players: 2, audience: 1)

    @room.reload
    assert_equal 2, User.players.where(room: @room).count
    assert_round_consistent(@room.current_game.current_game_prompt)
  end

  test "Results rebuilds the round when a real player joins an existing simulation" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    simulate(RoomStatus::Results, players: 3, audience: 1)
    late = User.create!(room: @room, name: "Latecomer", role: User::PLAYER, discord_id: "late-1")

    DevPhaseSimulatorService.new(room: @room, target_status: RoomStatus::Results).call

    game_prompt = @room.reload.current_game.current_game_prompt
    assert Answer.exists?(game_prompt_id: game_prompt.id, user_id: late.id)
    assert_round_consistent(game_prompt)
  end

  test "FinalResults reconciles every round when players change" do
    setup_multi_prompt_story(num_blanks: 3)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    simulate(RoomStatus::FinalResults, players: 4, audience: 2)
    simulate(RoomStatus::FinalResults, players: 2, audience: 2)
    simulate(RoomStatus::FinalResults, players: 3, audience: 1)

    game = @room.reload.current_game
    GamePrompt.where(game_id: game.id).find_each { |gp| assert_round_consistent(gp) }
    assert_equal RoomStatus::FinalResults, @room.status
  end

  test "Voting reconciles answers and drops stale ballots and winners when players change" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    simulate(RoomStatus::Results, players: 4, audience: 1)
    simulate(RoomStatus::Voting, players: 2)

    @room.reload
    game_prompt = @room.current_game.current_game_prompt
    assert_equal RoomStatus::Voting, @room.status
    assert_equal User.players.where(room: @room).pluck(:id).sort,
      Answer.where(game_prompt_id: game_prompt.id).pluck(:user_id).sort
    assert_not Answer.exists?(game_prompt_id: game_prompt.id, won: true)
    assert_not Vote.by_players.where(game_prompt_id: game_prompt.id).exists?
    assert_equal [ UserStatus::Voting ], User.players.where(room: @room).pluck(:status).uniq
  end

  test "Answering marks newly added players as answering" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)

    simulate(RoomStatus::Answering, players: 2)
    simulate(RoomStatus::Answering, players: 4)

    assert_equal [ UserStatus::Answering ], User.players.where(room: @room).pluck(:status).uniq
    assert_equal 4, User.players.where(room: @room).count
  end

  [
    RoomStatus::Answering,
    RoomStatus::Voting,
    RoomStatus::Results,
    RoomStatus::FinalResults,
    RoomStatus::Credits
  ].each do |status|
    test "repeating a valid #{status} simulation is stable and starts no live timers" do
      setup_multi_prompt_story(num_blanks: 2)
      @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "ranked_top_3")

      timer_jobs = [ AnsweringTimesUpJob, VotingTimesUpJob, AnswerSubmittedJob, VoteSubmittedJob ]
      assert_no_enqueued_jobs only: timer_jobs do
        simulate(status, players: 4, audience: 2)
      end
      before = snapshot(@room.reload.current_game_id)

      assert_no_enqueued_jobs only: timer_jobs do
        2.times { simulate(status, players: 4, audience: 2) }
      end

      assert_equal before, snapshot(before[:game])
      assert_nil @room.reload.current_game.next_game_phase_time
      assert_equal status, @room.status
    end
  end
  test "Voting clears incomplete ranked ballots after trimming a player" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "ranked_top_3")

    simulate(RoomStatus::Voting, players: 4)
    game_prompt = @room.reload.current_game.current_game_prompt
    answers = Answer.where(game_prompt_id: game_prompt.id).to_a
    answers.each do |voter_answer|
      answers.reject { |answer| answer.user_id == voter_answer.user_id }.each_with_index do |answer, index|
        Vote.create!(user_id: voter_answer.user_id, answer: answer, game: @room.current_game,
          game_prompt: game_prompt, rank: index + 1, vote_type: "player")
      end
    end

    simulate(RoomStatus::Voting, players: 3)

    remaining = User.players.where(room: @room).to_a
    assert_equal 3, remaining.size
    assert_equal 0, Vote.by_players.where(game_prompt_id: game_prompt.id).count,
      "each remaining player must be able to submit a new complete ballot"
    assert_equal [ UserStatus::Voting ], remaining.map(&:status).uniq
    remaining.each do |player|
      Answer.where(game_prompt_id: game_prompt.id).where.not(user_id: player.id).order(:id).each_with_index do |answer, index|
        Vote.create!(user: player, answer: answer, game: @room.current_game,
          game_prompt: game_prompt, rank: index + 1, vote_type: "player")
      end
      assert_equal [ 1, 2 ], Vote.by_players.where(game_prompt_id: game_prompt.id, user_id: player.id).order(:rank).pluck(:rank)
    end
  end

  test "Results recalculates the winner after trimming a player with a valid ballot" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "vote_once")

    simulate(RoomStatus::Results, players: 3, audience: 0)
    game_prompt = @room.reload.current_game.current_game_prompt
    answers = Answer.where(game_prompt_id: game_prompt.id).order(:id).to_a
    Vote.where(game_prompt_id: game_prompt.id).delete_all
    Answer.where(game_prompt_id: game_prompt.id).update_all(won: nil)
    now = Time.current
    votes = [ [ answers[0], answers[2] ], [ answers[1], answers[2] ], [ answers[2], answers[1] ] ].map do |voter, target|
      { user_id: voter.user_id, answer_id: target.id, game_id: @room.current_game_id,
        game_prompt_id: game_prompt.id, vote_type: "player", created_at: now, updated_at: now }
    end
    Vote.insert_all!(votes)
    SelectWinnerService.new(game_prompt, @room).call
    assert_equal answers[2].id, Answer.find_by!(game_prompt_id: game_prompt.id, won: true).id
    surviving_vote_ids = Vote.by_players.where(game_prompt_id: game_prompt.id, user_id: answers.drop(1).map(&:user_id)).order(:id).pluck(:id)

    simulate(RoomStatus::Results, players: 2, audience: 0)

    assert_equal surviving_vote_ids, Vote.by_players.where(game_prompt_id: game_prompt.id).order(:id).pluck(:id)
    assert_equal answers[1].id, Answer.find_by!(game_prompt_id: game_prompt.id, won: true).id
  end

  test "Results preserves submitted player ballots when an audience member joins" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "vote_once")

    simulate(RoomStatus::Voting, players: 3)
    game_prompt = @room.reload.current_game.current_game_prompt
    player = User.players.where(room: @room).order(:id).first
    answer = Answer.where(game_prompt_id: game_prompt.id).where.not(user_id: player.id).order(:id).last
    submitted = Vote.create!(user: player, answer: answer, game: @room.current_game,
      game_prompt: game_prompt, vote_type: "player")
    simulate(RoomStatus::Results, players: 3, audience: 1)
    player_vote_ids = Vote.by_players.where(game_prompt_id: game_prompt.id).order(:id).pluck(:id)
    winner_id = Answer.find_by!(game_prompt_id: game_prompt.id, won: true).id

    simulate(RoomStatus::Results, players: 3, audience: 2)

    assert_includes Vote.by_players.where(game_prompt_id: game_prompt.id).pluck(:id), submitted.id
    assert_equal player_vote_ids, Vote.by_players.where(game_prompt_id: game_prompt.id).order(:id).pluck(:id)
    assert_equal winner_id, Answer.find_by!(game_prompt_id: game_prompt.id, won: true).id
    assert_equal 2, Vote.by_audience.where(game_prompt_id: game_prompt.id).distinct.count(:user_id)
  end

  test "Results preserves submitted ballots when advancing a partly voted round" do
    StoryPrompt.create!(story: @story, blank: @blank, prompt: @prompt)
    @room.update!(status: RoomStatus::WaitingRoom, current_game: nil, voting_style: "ranked_top_3")

    simulate(RoomStatus::Voting, players: 4)
    game_prompt = @room.reload.current_game.current_game_prompt
    player = User.players.where(room: @room).order(:id).first
    submitted_ids = Answer.where(game_prompt_id: game_prompt.id).where.not(user_id: player.id).order(:id).map.with_index do |answer, index|
      Vote.create!(user: player, answer: answer, game: @room.current_game,
        game_prompt: game_prompt, rank: index + 1, vote_type: "player").id
    end

    simulate(RoomStatus::Results, players: 4, audience: 1)

    assert_equal submitted_ids, Vote.by_players.where(game_prompt_id: game_prompt.id, user_id: player.id).order(:rank).pluck(:id)
    assert_round_consistent(game_prompt)
  end

  [ RoomStatus::Results, RoomStatus::FinalResults ].each do |status|
    test "#{status} keeps a callback-free default winner with no players" do
      setup_multi_prompt_story(num_blanks: 2)
      creator = User.create!(room: @room, name: "Creator", role: User::CREATOR)
      @room.update!(status: RoomStatus::WaitingRoom, current_game: nil)
      live_jobs = [ AnswerSubmittedJob, AnsweringTimesUpJob, VotingTimesUpJob, VoteSubmittedJob ]

      assert_no_enqueued_jobs only: live_jobs do
        simulate(status, players: 0, audience: 0)
      end
      game_id = @room.reload.current_game_id
      first = snapshot(game_id)
      game_prompts = status == RoomStatus::Results ? [ @room.current_game.current_game_prompt ] : GamePrompt.where(game_id: game_id)
      game_prompts.each do |game_prompt|
        answer = Answer.find_by!(game_prompt_id: game_prompt.id, won: true)
        assert_equal creator.id, answer.user_id
        assert_equal Answer::DEFAULT_ANSWER, answer.text
      end

      assert_no_enqueued_jobs only: live_jobs do
        simulate(status, players: 0, audience: 0)
      end
      assert_equal first, snapshot(game_id)
    end
  end
end
