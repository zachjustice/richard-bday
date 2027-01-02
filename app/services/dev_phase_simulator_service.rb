class DevPhaseSimulatorService
  Success = Data.define(:room)
  Failure = Data.define(:error)

  SUPPORTED_STATUSES = [
    RoomStatus::WaitingRoom,
    RoomStatus::StorySelection,
    RoomStatus::Answering,
    RoomStatus::Voting,
    RoomStatus::Results,
    RoomStatus::FinalResults,
    RoomStatus::Credits
  ].freeze

  DEFAULT_PLAYER_COUNT_FOR_ANSWERING = User::MAX_PLAYERS
  DEFAULT_AUDIENCE_COUNT_FOR_RESULTS = User::MAX_AUDIENCE
  PHASES_THAT_NEED_FULL_GAME = [
    RoomStatus::Answering,
    RoomStatus::Voting,
    RoomStatus::Results,
    RoomStatus::FinalResults,
    RoomStatus::Credits
  ].freeze
  PHASES_THAT_NEED_AUDIENCE = [
    RoomStatus::Results,
    RoomStatus::FinalResults,
    RoomStatus::Credits
  ].freeze

  def initialize(room:, target_status:, player_count: nil, audience_count: nil)
    @room = room
    @target_status = target_status
    @player_count = player_count
    @audience_count = audience_count
    @removed_answer_prompt_ids = Set.new
    @removed_player_vote_prompt_ids = Set.new
  end

  def call
    unless SUPPORTED_STATUSES.include?(@target_status)
      return Failure.new(error: "Unsupported target_status: #{@target_status.inspect}. Supported: #{SUPPORTED_STATUSES.inspect}")
    end

    if PHASES_THAT_NEED_FULL_GAME.include?(@target_status) && !User.players.where(room: @room).exists?
      @player_count ||= DEFAULT_PLAYER_COUNT_FOR_ANSWERING
    end

    if PHASES_THAT_NEED_AUDIENCE.include?(@target_status) && !User.audience.where(room: @room).exists?
      @audience_count ||= DEFAULT_AUDIENCE_COUNT_FOR_RESULTS
    end

    seed_users if @player_count || @audience_count

    # Lobby phases carry no fixtures, so reaching them again is a no-op. Game
    # phases always reconcile: each seed step only writes what the current
    # players and audience invalidated, so repeating a valid simulation is
    # stable and a changed roster rebuilds the answers, votes and winners.
    return Success.new(room: @room) if at_lobby_target?

    case @target_status
    when RoomStatus::WaitingRoom
      seed_waiting_room
    when RoomStatus::StorySelection
      seed_story_selection
    when RoomStatus::Answering
      seed_answering
    when RoomStatus::Voting
      seed_voting
    when RoomStatus::Results
      seed_results
    when RoomStatus::FinalResults
      seed_final_results
    when RoomStatus::Credits
      seed_credits
    end

    Success.new(room: @room)
  end

  private

  def at_lobby_target?
    @room.status == @target_status &&
      [ RoomStatus::WaitingRoom, RoomStatus::StorySelection ].include?(@target_status)
  end

  def seed_waiting_room
    if @room.current_game
      @room.current_game.update!(current_game_prompt: nil, dev_seeded: true)
    end
    @room.update!(
      status: RoomStatus::WaitingRoom,
      current_game: nil
    )
  end

  def seed_story_selection
    @room.update!(
      status: RoomStatus::StorySelection,
      current_game: nil
    )
  end

  def seed_answering
    if @room.status == RoomStatus::Answering && dev_seeded_game_with_prompt?
      game_prompt = @room.current_game.current_game_prompt
      # Keep answers real players submitted, drop any from departed players,
      # and clear votes or winners that do not belong in Answering.
      Vote.where(game_prompt_id: game_prompt.id).delete_all
      answers = Answer.where(game_prompt_id: game_prompt.id)
      answers.where(won: true).update_all(won: nil)
      player_ids = User.players.where(room: @room).pluck(:id)
      answers.where.not(user_id: player_ids).delete_all
      sync_player_statuses(answers.pluck(:user_id), done: UserStatus::Answered, pending: UserStatus::Answering)
      return
    end

    create_answering_game
  end

  def create_answering_game
    story = Story.where(published: true).order(:title).first
    if story.nil?
      raise "DevPhaseSimulator cannot seed Answering: no published stories exist (Story.where(published: true).order(:title).first returned nil)"
    end

    game = Game.create!(story: story, room: @room, dev_seeded: true)
    first_game_prompt = create_game_prompts(story, game).first

    game.update!(current_game_prompt: first_game_prompt)
    @room.update!(
      status: RoomStatus::Answering,
      current_game: game
    )

    User.players.where(room: @room).update_all(status: UserStatus::Answering)
  end

  def seed_voting
    ensure_dev_seeded_game_with_prompt

    game = @room.current_game
    game_prompt = game.current_game_prompt
    # Voting has no winner yet. Keep complete submitted ballots and remove
    # entire incomplete ballots so those players can submit again.
    Answer.where(game_prompt_id: game_prompt.id, won: true).update_all(won: nil)
    reconcile_answers(game, game_prompt)
    reconcile_player_ballots(game, game_prompt, seed_missing: false)
    remove_votes_from_outsiders(game_prompt)

    answers = Answer.where(game_prompt_id: game_prompt.id, game_id: game.id).to_a
    votes = Vote.by_players.where(game_prompt_id: game_prompt.id).to_a.group_by(&:user_id)
    voted_ids = votes.select { |user_id, ballot| ballot_complete?(user_id, ballot, answers) }.keys
    sync_player_statuses(voted_ids, done: UserStatus::Voted, pending: UserStatus::Voting)
    @room.update!(status: RoomStatus::Voting)
  end

  def seed_results
    ensure_dev_seeded_game_with_prompt

    game = @room.current_game
    reconcile_round(game, game.current_game_prompt)

    set_player_status(UserStatus::Voted)
    @room.update!(status: RoomStatus::Results)
  end

  def seed_final_results
    ensure_dev_seeded_game_with_prompt

    game = @room.current_game
    prompts = GamePrompt.where(game_id: game.id).order(:order).to_a
    prompts.each { |gp| reconcile_round(game, gp) }
    game.update!(current_game_prompt: prompts.last) if prompts.any?

    set_player_status(UserStatus::Voted)
    @room.update!(status: RoomStatus::FinalResults)
  end

  def seed_credits
    seed_final_results
    @room.update!(status: RoomStatus::Credits)
  end

  def dev_seeded_game_with_prompt?
    @room.current_game&.dev_seeded? && @room.current_game.current_game_prompt_id.present?
  end

  def ensure_dev_seeded_game_with_prompt
    return if dev_seeded_game_with_prompt?
    create_answering_game
  end

  def set_player_status(status)
    User.players.where(room: @room).where.not(status: status).update_all(status: status)
  end

  def sync_player_statuses(done_ids, done:, pending:)
    players = User.players.where(room: @room)
    players.where(id: done_ids).where.not(status: done).update_all(status: done)
    players.where.not(id: done_ids).where.not(status: pending).update_all(status: pending)
  end

  def remove_votes_from_outsiders(game_prompt)
    votes = Vote.where(game_prompt_id: game_prompt.id)
    votes.by_players.where.not(user_id: User.players.where(room: @room).select(:id)).delete_all
    votes.by_audience.where.not(user_id: User.audience.where(room: @room).select(:id)).delete_all
  end

  # Reconcile each ballot independently so audience changes and missing
  # voters do not erase valid player submissions.
  def reconcile_round(game, game_prompt)
    answers_changed = reconcile_answers(game, game_prompt)
    answers_changed ||= @removed_answer_prompt_ids.include?(game_prompt.id)
    ensure_default_winner(game, game_prompt)
    player_votes_changed = reconcile_player_ballots(game, game_prompt, seed_missing: true)
    player_votes_changed ||= @removed_player_vote_prompt_ids.include?(game_prompt.id)
    reconcile_audience_ballots(game, game_prompt)

    if answers_changed || player_votes_changed
      Answer.where(game_prompt_id: game_prompt.id, won: true).update_all(won: nil)
    end
    if answers_changed || player_votes_changed || !Answer.exists?(game_prompt_id: game_prompt.id, won: true)
      SelectWinnerService.new(game_prompt, @room).call
    end
  end

  # One answer per current player. A creator's default winner is also valid
  # while the roster is empty. Returns true when answers change.
  def reconcile_answers(game, game_prompt)
    player_ids = User.players.where(room: @room).pluck(:id)
    answers = Answer.where(game_prompt_id: game_prompt.id)
    default_winner_id = if player_ids.empty?
      creator_id = User.creator.where(room: @room).pick(:id)
      answers.find_by(user_id: creator_id, game_id: game.id, text: Answer::DEFAULT_ANSWER, won: true)&.id if creator_id
    end
    stale_ids = answers.where.not(user_id: player_ids).pluck(:id) - [ default_winner_id ]
    if stale_ids.any?
      Vote.where(answer_id: stale_ids).delete_all
      Answer.where(id: stale_ids).delete_all
    end

    missing_ids = player_ids - answers.pluck(:user_id)
    insert_answers(game, game_prompt, missing_ids)

    stale_ids.any? || missing_ids.any?
  end

  # The default answer belongs to the creator, not the player roster. Insert
  # directly so AnswerSubmittedJob cannot advance a live phase or start a timer.
  def ensure_default_winner(game, game_prompt)
    return if User.players.where(room: @room).exists?
    return if Answer.where(game_prompt_id: game_prompt.id).exists?
    creator_id = User.creator.where(room: @room).pick(:id)
    return unless creator_id

    now = Time.current
    Answer.insert_all!([ {
      user_id: creator_id, game_prompt_id: game_prompt.id, game_id: game.id,
      text: Answer::DEFAULT_ANSWER, won: true, created_at: now, updated_at: now
    } ])
  end

  def reconcile_player_ballots(game, game_prompt, seed_missing:)
    answers = Answer.where(game_prompt_id: game_prompt.id, game_id: game.id).to_a
    player_ids = User.players.where(room: @room).pluck(:id).to_set
    changed = false
    Vote.by_players.where(game_prompt_id: game_prompt.id).to_a.group_by(&:user_id).each do |user_id, ballot|
      next if player_ids.include?(user_id) && ballot.all? { |vote| vote.game_id == game.id } &&
        ballot_complete?(user_id, ballot, answers)

      Vote.where(id: ballot.map(&:id)).delete_all
      changed = true
    end
    changed = seed_player_votes(game, game_prompt) || changed if seed_missing
    changed
  end

  def reconcile_audience_ballots(game, game_prompt)
    answer_ids = Answer.where(game_prompt_id: game_prompt.id, game_id: game.id).pluck(:id).to_set
    audience_ids = User.audience.where(room: @room).pluck(:id).to_set
    Vote.by_audience.where(game_prompt_id: game_prompt.id).to_a.group_by(&:user_id).each do |user_id, ballot|
      valid = audience_ids.include?(user_id) && ballot.size.between?(1, Vote::MAX_AUDIENCE_KUDOS) &&
        ballot.all? { |vote| vote.game_id == game.id && answer_ids.include?(vote.answer_id) && vote.rank.nil? }
      Vote.where(id: ballot.map(&:id)).delete_all unless valid
    end
    seed_audience_votes(game, game_prompt)
  end

  # Inserted without callbacks: AnswerSubmittedJob would otherwise try to
  # advance the room through the live phase flow and start its timers.
  def insert_answers(game, game_prompt, user_ids)
    return if user_ids.empty?

    now = Time.current
    records = user_ids.map do |user_id|
      {
        user_id: user_id,
        game_prompt_id: game_prompt.id,
        game_id: game.id,
        text: Faker::Lorem.sentence(word_count: rand(5...20)).gsub(".", "")[0...Answer::ANSWER_MAX_LENGTH],
        created_at: now,
        updated_at: now
      }
    end
    Answer.insert_all!(records)
  end

  # A player's ballot covers as many ranks as the room allows (one vote for
  # vote_once), only for other players' answers in this round.
  def ballot_complete?(player_id, ballot, answers)
    eligible_ids = answers.reject { |a| a.user_id == player_id }.map(&:id).to_set
    expected = [ eligible_ids.size, @room.ranked_voting? ? @room.max_ranks : 1 ].min
    return false unless ballot.size == expected
    return false unless ballot.all? { |v| eligible_ids.include?(v.answer_id) }
    return false unless ballot.map(&:answer_id).uniq.size == ballot.size

    ranks = ballot.map(&:rank)
    @room.ranked_voting? ? ranks.sort == (1..expected).to_a : ranks.all?(&:nil?)
  end

  def seed_player_votes(game, game_prompt)
    answers = Answer.where(game_prompt_id: game_prompt.id, game_id: game.id).to_a
    return false if answers.empty?

    voted_user_ids = Vote.by_players.where(game_prompt_id: game_prompt.id).pluck(:user_id).to_set
    now = Time.current
    records = []

    User.players.where(room: @room).find_each do |player|
      next if voted_user_ids.include?(player.id)
      other_answers = answers.reject { |a| a.user_id == player.id }
      next if other_answers.empty?

      if @room.ranked_voting?
        other_answers.first(@room.max_ranks).each_with_index do |answer, idx|
          records << vote_attrs(player.id, answer.id, game.id, game_prompt.id, idx + 1, "player", now)
        end
      else
        records << vote_attrs(player.id, other_answers.first.id, game.id, game_prompt.id, nil, "player", now)
      end
    end

    Vote.insert_all!(records) if records.any?
    records.any?
  end

  def seed_audience_votes(game, game_prompt)
    audience_members = User.audience.where(room: @room).to_a
    answers = Answer.where(game_prompt_id: game_prompt.id, game_id: game.id).to_a
    return if audience_members.empty? || answers.empty?

    voted_audience_ids = Vote.by_audience.where(game_prompt_id: game_prompt.id).pluck(:user_id).to_set
    now = Time.current
    records = []

    audience_members.each do |aud|
      next if voted_audience_ids.include?(aud.id)
      stars = rand(1..Vote::MAX_AUDIENCE_KUDOS)
      stars.times do
        records << vote_attrs(aud.id, answers.sample.id, game.id, game_prompt.id, nil, "audience", now)
      end
    end

    Vote.insert_all!(records) if records.any?
  end

  def vote_attrs(user_id, answer_id, game_id, game_prompt_id, rank, vote_type, now)
    {
      user_id: user_id,
      answer_id: answer_id,
      game_id: game_id,
      game_prompt_id: game_prompt_id,
      rank: rank,
      vote_type: vote_type,
      created_at: now,
      updated_at: now
    }
  end

  def create_game_prompts(story, game)
    blanks = Blank.where(story_id: story.id).order(:id)
    selected_prompts = []
    blanks.map.with_index do |blank, order|
      available = StoryPrompt.where(blank: blank).where.not(prompt_id: selected_prompts).order(:id)
      if available.empty?
        raise "DevPhaseSimulator: no prompts available for blank #{blank.id} (tags: #{blank.tags}) in story #{story.id}"
      end
      story_prompt = available.first
      selected_prompts << story_prompt.prompt_id
      GamePrompt.create!(
        game: game,
        prompt: story_prompt.prompt,
        blank: blank,
        order: order
      )
    end
  end

  def seed_users
    if @player_count
      target_players = @player_count.to_i
      current_player_count = User.players.where(room: @room).count

      if target_players > current_player_count
        Faker::Name.unique.clear
        (target_players - current_player_count).times do
          User.create!(
            room: @room,
            name: unique_fake_name(@room),
            role: User::PLAYER
          )
        end
      elsif target_players < current_player_count && PHASES_THAT_NEED_FULL_GAME.include?(@target_status)
        excess = current_player_count - target_players
        to_trim = fake_players_scope(@room).order(:created_at).limit(excess)
        destroy_users_and_related(to_trim)
      end
    end

    if @audience_count
      target_audience = @audience_count.to_i
      current_audience_count = User.audience.where(room: @room).count

      if target_audience > current_audience_count
        (target_audience - current_audience_count).times do
          User.create!(
            room: @room,
            name: "DevAud#{SecureRandom.hex(3)}",
            role: User::AUDIENCE
          )
        end
      elsif target_audience < current_audience_count && PHASES_THAT_NEED_AUDIENCE.include?(@target_status)
        excess = current_audience_count - target_audience
        to_trim = fake_audience_scope(@room).order(:created_at).limit(excess)
        destroy_users_and_related(to_trim)
      end
    end
  end

  # A real player has a discord_id (Discord activity) or at least one Session
  # (web flow). Fake players have neither, so we trim only those.
  def fake_players_scope(room)
    User.players.where(room: room, discord_id: nil).where.missing(:sessions)
  end

  # Same heuristic for audience members.
  def fake_audience_scope(room)
    User.audience.where(room: room, discord_id: nil).where.missing(:sessions)
  end

  # FK cleanup before destroy_all — fake users may have Vote/Answer rows from a
  # prior phase seed (e.g. trimming after a Results call left votes behind),
  # and other players' votes may point at the answers being removed. The
  # phase seed that follows rebuilds the affected ballots and winners.
  # Neither Vote nor Answer is wired to cascade from User on the DB side.
  def destroy_users_and_related(user_scope)
    user_ids = user_scope.pluck(:id)
    return if user_ids.empty?
    answers = Answer.where(user_id: user_ids)
    answer_ids = answers.pluck(:id)
    @removed_answer_prompt_ids.merge(answers.pluck(:game_prompt_id))
    votes = Vote.where(user_id: user_ids).or(Vote.where(answer_id: answer_ids))
    @removed_player_vote_prompt_ids.merge(votes.by_players.pluck(:game_prompt_id))
    votes.delete_all
    Answer.where(id: answer_ids).delete_all
    User.where(id: user_ids).destroy_all
  end

  def unique_fake_name(room)
    existing_names = User.where(room: room).pluck(:name).to_set
    10.times do
      candidate = Faker::Name.unique.name[0...15]
      return candidate unless existing_names.include?(candidate)
    end
    "DevPlayer#{SecureRandom.hex(3)}"
  end
end
