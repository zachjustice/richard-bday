class Room < ApplicationRecord
  MIN_WAITING_TIME_SECONDS = 30
  MAX_WAITING_TIME_SECONDS = 20.minutes.to_i

  VOTING_STYLES = %w[vote_once ranked_top_3].freeze

  # Default configs for each voting style
  VOTING_STYLE_DEFAULTS = {
    "vote_once" => {},
    "ranked_top_3" => { "max_ranks" => 3, "points" => { "1" => 30, "2" => 20, "3" => 10 } }
  }.freeze

  validates :code, presence: true
  validates :time_to_answer_seconds, numericality: {
    only_integer: true,
    greater_than_or_equal_to: MIN_WAITING_TIME_SECONDS,
    less_than_or_equal_to: MAX_WAITING_TIME_SECONDS,
    message: "must be between 30 and #{MAX_WAITING_TIME_SECONDS} seconds"
  }
  validates :time_to_vote_seconds, numericality: {
    only_integer: true,
    greater_than_or_equal_to: MIN_WAITING_TIME_SECONDS,
    less_than_or_equal_to: MAX_WAITING_TIME_SECONDS,
    message: "must be between 30 and #{MAX_WAITING_TIME_SECONDS} seconds"
  }
  validates :voting_style, inclusion: { in: VOTING_STYLES }

  # Technically, the game "belongs" to a "room"
  # but `belongs_to` really means the FK column is on the _this_ model.
  # which is the case- so use belongs_to instead of has_one
  belongs_to :current_game, class_name: "Game", optional: true

  def self.generate_unique_code(length: 4, max_retries: 10)
    max_retries.times do
      code = Array.new(length) { ("a".."z").to_a.sample }.join
      return code unless exists?(code: code)
    end
    raise "Failed to generate unique room code after #{max_retries} attempts"
  end

  # True while the given prompt of the given game is open for answers.
  # Callers that write answers should check this while holding the room lock.
  def accepting_answers_for?(game_id, game_prompt_id)
    status == RoomStatus::Answering &&
      game_id.present? && current_game_id == game_id &&
      current_game&.current_game_prompt_id == game_prompt_id
  end

  # [answered, total] for the "X of N done" counters. Player pages, host pages
  # and broadcasts all read this so their counts agree.
  def answer_progress
    players = User.players.where(room: self)
    [ players.where(status: UserStatus::Answered).count, players.count ]
  end

  # True while the given prompt of the given game is open for player ballots.
  # Callers that write player votes should check this while holding the room lock.
  def accepting_votes_for?(game_id, game_prompt_id)
    status == RoomStatus::Voting &&
      game_id.present? && current_game_id == game_id &&
      current_game&.current_game_prompt_id == game_prompt_id
  end

  # [voted, total] for the voting "X of N done" counters.
  def vote_progress
    players = User.players.where(room: self)
    [ players.where(status: UserStatus::Voted).count, players.count ]
  end

  # Number of choices a player's ballot must contain: one per rank, capped by
  # how many answers from other players exist. Zero means the ballot is empty.
  def required_ballot_size(eligible_answers_count)
    [ eligible_answers_count, max_ranks ].min
  end

  # A saved player ballot is final only when it has every required choice.
  # Call while holding the room lock when using this to decide whether to write.
  def player_ballot_complete?(user_id:, game_id:, game_prompt_id:)
    eligible_answer_ids = Answer.where(game_id: game_id, game_prompt_id: game_prompt_id)
      .where.not(user_id: user_id).pluck(:id)
    required = required_ballot_size(eligible_answer_ids.size)
    saved_votes = Vote.by_players.where(user_id: user_id, game_id: game_id, game_prompt_id: game_prompt_id)
      .order(:rank).pluck(:rank, :answer_id)
    return false unless saved_votes.size == required

    saved_answer_ids = saved_votes.map(&:last)
    return false unless saved_answer_ids.uniq.size == required && (saved_answer_ids - eligible_answer_ids).empty?

    !ranked_voting? || saved_votes.map(&:first) == (1..required).to_a
  end

  def ranked_voting?
    voting_style == "ranked_top_3"
  end

  def vote_once?
    voting_style == "vote_once"
  end

  # Get voting config for the current voting style
  def voting_config
    VOTING_STYLE_DEFAULTS[voting_style]
  end

  def max_ranks
    voting_config["max_ranks"] || 1
  end

  def points_for_rank(rank)
    return 1 if vote_once? || rank.nil?
    voting_config.dig("points", rank.to_s) || 0
  end

  def active_audience_count
    User.audience.where(room_id: id, is_active: true).count
  end

  def broadcast_audience_count
    count = active_audience_count

    # Waiting room / story selection badge
    Turbo::StreamsChannel.broadcast_replace_to(
      "rooms:#{id}:users",
      target: "waiting-room-audience-count",
      partial: "rooms/partials/audience_count_badge",
      locals: { audience_count: count }
    )

    # Discord navbar badge
    Turbo::StreamsChannel.broadcast_replace_to(
      "rooms:#{id}:users",
      target: "navbar-audience-count",
      partial: "shared/navbar_audience_badge",
      locals: { audience_count: count }
    )
  end
end
