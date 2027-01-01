class FinalStoryService
  ENDGAME_STATUSES = [ RoomStatus::FinalResults, RoomStatus::Credits ].freeze
  PLACEHOLDER_REGEX = /\{\d+\}/

  def initialize(game)
    @game = game
  end

  # Returns:
  #   story_text:              the story template
  #   blank_id_to_answer_text: { "{blank_id}" => [text, game_prompt_id] } covering
  #                            every placeholder, so each display renders the
  #                            same complete story
  #   missing_blank_ids:       blanks with no winning answer; they are filled
  #                            with Answer::DEFAULT_ANSWER and logged
  def call
    story_text = @game.story.text
    backfill_missing_winners if ENDGAME_STATUSES.include?(@game.room.status)

    winning_answers = Answer.where(game_id: @game.id, won: true).includes(game_prompt: :blank)
    blank_id_to_answer_text = winning_answers.each_with_object({}) do |ans, result|
      result["{#{ans.game_prompt.blank_id}}"] = [ ans.display_text, ans.game_prompt_id ]
    end

    missing_blank_ids = story_text.scan(PLACEHOLDER_REGEX).uniq.reject { |ph| blank_id_to_answer_text.key?(ph) }
    missing_blank_ids.each { |ph| blank_id_to_answer_text[ph] = [ Answer::DEFAULT_ANSWER, nil ] }
    flag_missing_blanks(missing_blank_ids) if missing_blank_ids.any?

    complete_story = story_text.gsub(PLACEHOLDER_REGEX, blank_id_to_answer_text)
    validate_story(complete_story, blank_id_to_answer_text, story_text)

    {
      story_text: story_text,
      blank_id_to_answer_text: blank_id_to_answer_text,
      missing_blank_ids: missing_blank_ids.map { |ph| ph.delete("{}").to_i }
    }
  end

  private

  # Every round has been played once the game reaches its endgame, so any
  # round still lacking a winner (a failed or interrupted selection) gets one
  # now. SelectWinnerService keeps an existing winner, so this is idempotent.
  def backfill_missing_winners
    won_prompt_ids = Answer.where(game_id: @game.id, won: true).select(:game_prompt_id)
    GamePrompt.where(game_id: @game.id).where.not(id: won_prompt_ids).order(:order).each do |game_prompt|
      Rails.logger.warn(
        "[FinalStoryService] Missing winner for GamePrompt #{game_prompt.id} in Game #{@game.id}; selecting one now"
      )
      SelectWinnerService.new(game_prompt, @game.room).call
    end
  end

  def flag_missing_blanks(missing_blank_ids)
    Rails.logger.error(
      "[FinalStoryService] Missing winners for blanks #{missing_blank_ids.join(', ')} in Game #{@game.id}, " \
      "StoryId: #{@game.story.id}; filled with the default answer"
    )
  end

  def validate_story(complete_story, blank_id_to_answer_text, story_text)
    includes_leftover_regex = complete_story.match?(PLACEHOLDER_REGEX)
    missing_answers = blank_id_to_answer_text.values.reject { |ans| complete_story.include?(ans.first) }

    if includes_leftover_regex || !missing_answers.empty?
      error_part1 = includes_leftover_regex ? "[LEFTOVER_REGEX]" : ""
      error_part2 = !missing_answers.empty? ? "[MISSING_ANSWERS]" : ""
      Rails.logger.error(
        "[FinalStoryService#validate_story] Generated invalid story! #{error_part1}#{error_part2} " \
        "missing_answers: `#{missing_answers.to_json}`, StoryId: #{@game.story.id}, " \
        "story_text: `#{story_text}`, complete_story: `#{complete_story}`"
      )
    end
  end
end
