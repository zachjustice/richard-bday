# app/models/prompt.rb
class Prompt < ApplicationRecord
  include SlurFilterable

  belongs_to :creator, class_name: "Editor"
  # A prompt that has been dealt into a game is part of that game's rounds
  # and final story; deleting it would drop a round from a live game or break
  # a finished one, so the delete is refused instead.
  has_many :game_prompts, dependent: :restrict_with_error
  has_many :story_prompts, dependent: :destroy

  validates :description, presence: true, uniqueness: true
  validates :tags, presence: true
  validates_slur_free :description, :tags
  validate :dealt_description_unchanged, on: :update

  def dealt_description_unchanged
    return unless will_save_change_to_description? && game_prompts.exists?

    errors.add(:description, "cannot be changed after this prompt has been used in a game")
  end

  def owned_by?(editor)
    creator_id == editor&.id
  end

  # Convert comma-separated tags to array
  def tags_array
    tags.split(",").map(&:strip).reject(&:blank?)
  end

  # Find blanks matching this prompt's tags
  def matching_blanks
    Blank.where(tags: tags)
  end
end
