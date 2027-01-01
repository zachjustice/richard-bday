# Persists exactly one winning answer for a game prompt. Safe to call more
# than once and from concurrent requests: the first winner saved is kept and
# returned, and the unique partial index on answers(game_prompt_id) WHERE
# won = 1 stops a second one from being written.
class SelectWinnerService
  def initialize(game_prompt, room)
    @game_prompt = game_prompt
    @room = room
  end

  # Returns the winning Answer, or nil when none could be chosen (flagged in
  # the log).
  def call
    existing = existing_winner
    return existing if existing

    # The room lock also serializes voting and the Results transition. Check
    # again inside it because another selector may have chosen the same answer
    # after the optimistic lookup above.
    winner, submitted = @room.with_lock do
      saved = existing_winner
      saved ? [ saved, false ] : choose_winner
    end
    AnswerSmoothingJob.perform_later(winner, winner.revision) if submitted && @room.smooth_answers?
    winner
  rescue ActiveRecord::RecordNotUnique
    # Another request saved a winner between our check and our write. Keep
    # theirs so every display shows the same answer.
    existing_winner
  end

  private

  def existing_winner
    Answer.find_by(game_prompt_id: @game_prompt.id, won: true)
  end

  # Returns [winner, submitted_by_player?].
  def choose_winner
    votes = Vote.by_players.where(game_prompt_id: @game_prompt.id)
    answers = Answer.where(game_prompt_id: @game_prompt.id).to_a
    points = RoundRanking.points_by_answer(votes)

    # Ties, including rounds where nobody voted, go to the earliest answer.
    winner = RoundRanking.rank_answers(answers, points).first
    if winner
      winner.update!(won: true)
      return [ winner, true ]
    end

    [ create_default_winner, false ]
  end

  # Nobody answered: the story still needs something in this blank.
  def create_default_winner
    creator = User.creator.find_by(room: @room)
    unless creator
      Rails.logger.error(
        "[SelectWinnerService] Missing winner: no answers and no creator user " \
        "for GamePrompt #{@game_prompt.id} in Room #{@room.id}"
      )
      return nil
    end

    Answer.create!(
      game: @game_prompt.game,
      game_prompt: @game_prompt,
      user: creator,
      text: Answer::DEFAULT_ANSWER,
      won: true
    )
  end
end
