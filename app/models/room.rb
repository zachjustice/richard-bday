class Room < ApplicationRecord
  MIN_WAITING_TIME_SECONDS = 30
  MAX_WAITING_TIME_SECONDS = 20.minutes.to_i

  # voting_style on a room is the choice for the *next* game. Each Game copies
  # it when created, so later changes never rescore earlier games.
  include VotingRules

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

  # Player vote writes must use the room lock before checking this, so the
  # Results transition cannot choose a winner between the check and the write.
  def accepting_votes_for?(game_id, game_prompt_id)
    status == RoomStatus::Voting &&
      game_id.present? && current_game_id == game_id &&
      current_game&.current_game_prompt_id == game_prompt_id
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
