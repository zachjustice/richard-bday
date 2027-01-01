class Answer < ApplicationRecord
  include SlurFilterable

  DEFAULT_ANSWER = "poop"
  ANSWER_MAX_LENGTH = 150
  belongs_to :game_prompt
  belongs_to :user
  belongs_to :game

  has_many :votes, dependent: :destroy

  validates :game_prompt_id, uniqueness: { scope: [ :user_id, :game_id ] }
  validates :text, length: { maximum: Answer::ANSWER_MAX_LENGTH }
  validates_slur_free :text

  # Every submission bumps `revision`, even when the text is unchanged, so the
  # job always runs. The job ignores itself if the answer was resubmitted or
  # reopened after it was enqueued. Other updates (won, smoothed_text) skip it.
  after_commit :enqueue_submission, on: [ :create, :update ]

  # Returns smoothed_text if available, otherwise original text.
  # Note: smoothed_text intentionally has no length validation - LLM may need
  # extra words for grammatical fit (capped at 2x original length by service).
  def display_text
    smoothed_text.presence || text
  end

  private

  def enqueue_submission
    return unless previously_new_record? || saved_change_to_revision?

    AnswerSubmittedJob.perform_later(self, revision)
  end
end
