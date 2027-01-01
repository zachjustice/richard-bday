# Shared ranking rules for a round, so every display (status screen, Discord
# results, avatar accolades, credits, final story) agrees on who won.
#
# Tie-break rule: when points (or audience kudos) are equal, the earliest
# submitted answer -- the lowest answer id -- ranks first. Ids never change,
# so the ordering is the same on every request and in every process.
module RoundRanking
  module_function

  # { answer_id => points } from player votes only.
  def points_by_answer(player_votes)
    player_votes.each_with_object(Hash.new(0)) do |vote, points|
      points[vote.answer_id] += vote.points
    end
  end

  # Answers ordered by points (highest first), ties by lowest answer id.
  def rank_answers(answers, points_by_answer)
    answers.sort_by { |answer| [ -points_by_answer[answer.id], answer.id ] }
  end

  # { answer_id => kudos } from audience votes only.
  def audience_kudos_counts(audience_votes)
    audience_votes.each_with_object(Hash.new(0)) do |vote, counts|
      counts[vote.answer_id] += 1
    end
  end

  # The answer id with the most audience kudos, ties by lowest answer id.
  # Returns nil when there are no audience votes.
  def audience_favorite_answer_id(kudos_counts)
    return nil if kudos_counts.empty?

    kudos_counts.min_by { |answer_id, count| [ -count, answer_id ] }.first
  end
end
