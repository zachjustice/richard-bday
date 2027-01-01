class Story < ApplicationRecord
  include SlurFilterable

  validates :title, presence: true, uniqueness: true
  validates :original_text, presence: true
  validates :text, presence: true
  validates_slur_free :title, :original_text, :text
  # Only checked when an editor publishes or edits a published story's
  # text, via save(context: :publication); drafts stay freely editable.
  validate :must_be_playable, on: :publication

  belongs_to :author, class_name: "Editor", optional: true
  has_many :story_prompts, dependent: :destroy
  has_many :blanks, dependent: :destroy
  has_many :story_genres, dependent: :destroy
  has_many :genres, through: :story_genres
  has_one :game

  scope :published, -> { where(published: true) }
  scope :owned_by, ->(editor) { where(author: editor) }
  scope :visible_to, ->(editor) {
    if editor
      where(published: true).or(where(author: editor))
    else
      where(published: true)
    end
  }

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

  # Reasons this story cannot be played, or [] when a game can start from it.
  # Drafts may be incomplete; this is enforced when a story is published and
  # again when a game starts.
  def playability_errors
    blank_ids = blanks.order(:id).pluck(:id)
    return [ "Story has no blanks" ] if blank_ids.empty?

    errors = []
    placeholder_ids = blank_placeholders
    unknown = (placeholder_ids - blank_ids).uniq
    unplaced = blank_ids - placeholder_ids
    errors << "Text references blanks that do not exist: #{format_blank_ids(unknown)}" if unknown.any?
    errors << "Blanks missing from the text: #{format_blank_ids(unplaced)}" if unplaced.any?

    with_prompts = StoryPrompt.where(story_id: id, blank_id: blank_ids).distinct.pluck(:blank_id)
    without_prompts = blank_ids - with_prompts
    if without_prompts.any?
      errors << "Blanks without prompt choices: #{format_blank_ids(without_prompts)}"
    else
      stranded = StoryPromptAllocator.new(self).unallocatable_blank_ids
      if stranded.any?
        errors << "Not enough distinct prompt choices for every blank " \
                  "(add more prompts to #{format_blank_ids(stranded)})"
      end
    end

    errors
  end

  def playable?
    playability_errors.empty?
  end

  # True when saving would publish the story or change a published story's
  # text, which is when the story must be playable.
  def publication_check_needed?
    published? && (new_record? || will_save_change_to_published? || will_save_change_to_text?)
  end

  private

  def must_be_playable
    playability_errors.each { |message| errors.add(:base, "Can't publish: #{message}") }
  end

  def format_blank_ids(ids)
    ids.map { |blank_id| "{#{blank_id}}" }.join(", ")
  end
end
