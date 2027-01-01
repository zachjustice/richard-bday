# Scoring rules shared by Room (the setting chosen for the next game) and Game
# (the rules a game was started with). Both expose a `voting_style` column.
module VotingRules
  extend ActiveSupport::Concern

  VOTING_STYLES = %w[vote_once ranked_top_3].freeze

  # Default configs for each voting style
  VOTING_STYLE_DEFAULTS = {
    "vote_once" => {},
    "ranked_top_3" => { "max_ranks" => 3, "points" => { "1" => 30, "2" => 20, "3" => 10 } }
  }.freeze

  included do
    validates :voting_style, inclusion: { in: VOTING_STYLES }
  end

  def ranked_voting?
    voting_style == "ranked_top_3"
  end

  def vote_once?
    voting_style == "vote_once"
  end

  def voting_config
    VOTING_STYLE_DEFAULTS[voting_style] || {}
  end

  def max_ranks
    voting_config["max_ranks"] || 1
  end

  def points_for_rank(rank)
    return 1 if vote_once? || rank.nil?
    voting_config.dig("points", rank.to_s) || 0
  end
end
