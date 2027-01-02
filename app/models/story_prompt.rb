class StoryPrompt < ApplicationRecord
  belongs_to :story
  belongs_to :blank
  belongs_to :prompt

  validates :story_id, presence: true
  validates :blank_id, presence: true
  validates :prompt_id, presence: true
  validates :blank_id, uniqueness: { scope: [ :story_id, :prompt_id ] }
  validate :blank_belongs_to_story

  private

  def blank_belongs_to_story
    return if blank.nil? || story_id.nil?
    return if blank.story_id == story_id

    errors.add(:blank, "does not belong to this story")
  end
end
