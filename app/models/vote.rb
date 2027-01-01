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

  # Only complete ballots from players in this room contribute to scores.
  # Keep selection and every presentation of player tallies on this query.
  def self.valid_player_votes(room:, game_prompt:)
    votes = by_players.where(game_id: game_prompt.game_id, game_prompt_id: game_prompt.id)
      .where(user_id: User.players.where(room: room).select(:id))
    complete_voter_ids = votes.distinct.pluck(:user_id).select do |user_id|
      room.player_ballot_complete?(
        user_id: user_id, game_id: game_prompt.game_id, game_prompt_id: game_prompt.id
      )
    end
    votes.where(user_id: complete_voter_ids)
  end

  def audience?
    vote_type == "audience"
  end

  def player?
    vote_type == "player"
  end

  # Points are determined by the room's config, not hardcoded
  def points
    return 0 if audience?
    game.room.points_for_rank(rank)
  end

  after_commit(on: :create) { VoteSubmittedJob.perform_later(self) }
end
