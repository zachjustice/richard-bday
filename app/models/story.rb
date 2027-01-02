class Story < ApplicationRecord
  include SlurFilterable

  validates :title, presence: true, uniqueness: true
  validates :original_text, presence: true
  validates :text, presence: true
  validates_slur_free :title, :original_text, :text
  validate :played_content_unchanged, on: :update

  belongs_to :author, class_name: "Editor", optional: true
  has_one :game
  # Played stories back their games' rounds and final stories. The restriction
  # is declared before the dependent blanks/prompts so it is checked first.
  has_many :games, dependent: :restrict_with_error
  has_many :story_prompts, dependent: :destroy
  has_many :blanks, dependent: :destroy
  has_many :story_genres, dependent: :destroy
  has_many :genres, through: :story_genres

  scope :published, -> { where(published: true) }
  scope :owned_by, ->(editor) { where(author: editor) }
  scope :visible_to, ->(editor) {
    if editor
      where(published: true).or(where(author: editor))
    else
      where(published: true)
    end
  }

  def played_content_unchanged
    return unless (will_save_change_to_text? || will_save_change_to_title?) && games.exists?

    errors.add(:text, "cannot be changed after this story has been played in a game") if will_save_change_to_text?
    errors.add(:title, "cannot be changed after this story has been played in a game") if will_save_change_to_title?
  end

  def owned_by?(editor)
    author_id == editor&.id
  end

  # Parse text to find blank placeholders {blank_id}
  def blank_placeholders
    text.scan(/\{(\d+)\}/).flatten.map(&:to_i)
  end

  # Validate all blanks are used in text
  def validate_blanks
    used_blank_ids = blank_placeholders
    blank_ids = blanks.pluck(:id)

    missing = blank_ids - used_blank_ids
    unused = used_blank_ids - blank_ids

    { missing: missing, unused: unused, valid: missing.empty? && unused.empty? }
  end
end
