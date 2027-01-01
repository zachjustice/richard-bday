class Vote < ApplicationRecord
  MAX_AUDIENCE_KUDOS = 5

  belongs_to :user
  belongs_to :answer
  belongs_to :game
  belongs_to :game_prompt

  validates :rank, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :rank, absence: true, if: :audience?
  validates :vote_type, inclusion: { in: %w[player audience] }

  scope :by_players, -> { where(vote_type: "player") }
  scope :by_audience, -> { where(vote_type: "audience") }

  def audience?
    vote_type == "audience"
  end

  def player?
    vote_type == "player"
  end

  # Points follow the rules the game started with, not the room's current
  # setting, so earlier games keep their scores.
  def points
    return 0 if audience?
    game.points_for_rank(rank)
  end

  after_commit(on: :create) { VoteSubmittedJob.perform_later(self) }
end
