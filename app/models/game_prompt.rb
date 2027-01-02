class GamePrompt < ApplicationRecord
  belongs_to :prompt
  belongs_to :game
  belongs_to :blank

  validates :prompt_id, presence: true
  validates :game_id, presence: true
  validates :blank_id, presence: true
  validates :prompt_id, uniqueness: { scope: [ :game_id, :blank_id ] }
  # Checked when the round is dealt; later story edits must not make a
  # game's existing rounds unsavable.
  validate :blank_belongs_to_game_story, on: :create

  private

  def blank_belongs_to_game_story
    return if blank.nil? || game.nil?
    return if blank.story_id == game.story_id

    errors.add(:blank, "does not belong to the game's story")
  end
end
