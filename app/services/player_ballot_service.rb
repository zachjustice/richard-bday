# Validates and stores one player's ballot for the current prompt.
#
# The whole check-and-insert runs under the room lock, so overlapping
# submissions from the same player are serialized: the first complete ballot
# is stored and later ones are reported as duplicates. Invalid ballots store
# nothing, so the player can fix the ballot and submit again.
class PlayerBallotService
  Accepted = Data.define(:duplicate)
  Rejected = Data.define(:error, :closed)

  CLOSED = "Voting for this round is closed."
  SELF_VOTE = "You can't vote for your own answer."
  MISMATCH = "That answer isn't part of this round."
  REPEATED = "Each answer can only be ranked once."
  INELIGIBLE = "Only active players in this room can vote."

  def initialize(room:, user:, game_prompt_id:, answer_id: nil, rankings: nil)
    @room = room
    @user = user
    @game_prompt_id = Integer(game_prompt_id.to_s, exception: false)
    @answer_id = answer_id
    @rankings = rankings
  end

  def call
    result = nil
    game_id = nil

    @room.with_lock do
      game_id = @room.current_game_id
      unless @game_prompt_id && @room.accepting_votes_for?(game_id, @game_prompt_id)
        result = Rejected.new(error: CLOSED, closed: true)
        next
      end

      @user.reload
      unless @user.player? && @user.is_active && @user.room_id == @room.id
        result = Rejected.new(error: INELIGIBLE, closed: true)
        next
      end

      existing_votes = Vote.by_players.where(
        user_id: @user.id, game_id: game_id, game_prompt_id: @game_prompt_id
      )
      if existing_votes.exists? && @room.player_ballot_complete?(
        user_id: @user.id, game_id: game_id, game_prompt_id: @game_prompt_id
      )
        result = Accepted.new(duplicate: true)
        next
      end

      answers = Answer.where(game_id: game_id, game_prompt_id: @game_prompt_id).pluck(:id, :user_id)
      own_ids = answers.filter_map { |id, user_id| id if user_id == @user.id }
      eligible_ids = answers.filter_map { |id, user_id| id unless user_id == @user.id }
      required = @room.current_game.required_ballot_size(eligible_ids.size)

      choices, error = requested_choices(required)
      error ||= validate_choices(choices, required, eligible_ids, own_ids)
      if error
        result = Rejected.new(error: error, closed: false)
        next
      end

      # A prior controller could save only rank one. Replace that partial
      # ballot after validating the full retry, in this locked transaction.
      existing_votes.delete_all
      choices.each_with_index do |answer_id, index|
        Vote.create!(
          answer_id: answer_id,
          user_id: @user.id,
          game_id: game_id,
          game_prompt_id: @game_prompt_id,
          rank: @room.current_game.ranked_voting? ? index + 1 : nil,
          vote_type: "player"
        )
      end
      result = Accepted.new(duplicate: false)
    end

    # Finalize right away so the voter's next page already shows them as done.
    # The queued VoteSubmittedJob will find the ballot finalized and do nothing.
    if result.is_a?(Accepted)
      GamePhasesService.new(@room).finalize_player_ballot(
        @user, expected_game_id: game_id, expected_game_prompt_id: @game_prompt_id
      )
    end
    result
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    Rejected.new(error: e.message, closed: false)
  end

  private

  # Returns [answer_ids ordered by rank, error].
  def requested_choices(required)
    if @room.current_game.ranked_voting?
      ranked_choices(required)
    else
      id = parse_id(@answer_id)
      return [ [], nil ] if @answer_id.blank?
      return [ [], MISMATCH ] unless id
      [ [ id ], nil ]
    end
  end

  def ranked_choices(required)
    return [ [], nil ] if @rankings.blank?
    return [ [], partial_message(required) ] unless @rankings.respond_to?(:to_unsafe_h) || @rankings.is_a?(Hash)

    hash = @rankings.respond_to?(:to_unsafe_h) ? @rankings.to_unsafe_h : @rankings
    filled = hash.to_h.reject { |_rank, id| id.blank? }
    ranks = filled.keys.map { |rank| Integer(rank.to_s, exception: false) }
    return [ [], partial_message(required) ] unless ranks.all? && ranks.sort == (1..filled.size).to_a

    ids = filled.sort_by { |rank, _| rank.to_i }.map { |_, id| parse_id(id) }
    return [ [], MISMATCH ] unless ids.all?
    [ ids, nil ]
  end

  def validate_choices(choices, required, eligible_ids, own_ids)
    return REPEATED if choices.uniq.size != choices.size
    return SELF_VOTE if choices.any? { |id| own_ids.include?(id) }
    return MISMATCH if choices.any? { |id| !eligible_ids.include?(id) }
    return partial_message(required) if choices.size != required
    nil
  end

  def partial_message(required)
    if @room.current_game.ranked_voting?
      "Rank your top #{required} #{"answer".pluralize(required)} before submitting."
    else
      "Choose an answer before submitting."
    end
  end

  def parse_id(value)
    value.is_a?(Integer) ? value : Integer(value.to_s, exception: false)
  end
end
