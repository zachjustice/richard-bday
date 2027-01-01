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

  # Every phase or game change gets a higher phase_version. Navigation
  # broadcasts and check_navigation replies carry it so clients can discard
  # destinations older than the page they are already on.
  before_save :advance_phase_version, if: -> { will_save_change_to_status? || will_save_change_to_current_game_id? }

  NAV_UPDATES_STREAM = "nav-updates".freeze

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

  # Send every player subscribed to nav-updates to `target`. Call it once the
  # transition that produced `target` has been saved: the message goes out
  # only after the surrounding transaction commits, and is dropped if it rolls
  # back, so clients are never sent to a phase that does not exist yet.
  def broadcast_phase_navigation(target, version: phase_version)
    room_id = id
    ActiveRecord.after_all_transactions_commit do
      Turbo::StreamsChannel.broadcast_action_to(
        "rooms:#{room_id}:#{NAV_UPDATES_STREAM}",
        action: :navigate,
        target: target,
        attributes: { "phase-version" => version, "room-id" => room_id }
      )
    end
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

  private

  def advance_phase_version
    self.phase_version = phase_version.to_i + 1
  end
end
