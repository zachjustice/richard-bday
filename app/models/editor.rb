class Editor < ApplicationRecord
  has_secure_password
  has_many :editor_sessions, dependent: :destroy
  has_many :editor_password_resets, dependent: :destroy
  has_many :editor_email_changes, dependent: :destroy
  has_one :editor_invitation, dependent: :nullify
  has_many :stories, foreign_key: :author_id, dependent: :nullify, inverse_of: :author
  has_many :prompts, foreign_key: :creator_id, dependent: :nullify, inverse_of: :creator

  validates :username, presence: true, uniqueness: true
  validates :username, length: { minimum: 3, maximum: 30 }
  validates :password, length: { minimum: 8 }, if: -> { password.present? }
  validates :email, presence: true, uniqueness: { message: "is already registered" }
  validates :email, format: { with: URI::MailTo::EMAIL_REGEXP, message: "must be valid" }

  before_validation :normalize_email

  # Changes the password and retires credentials issued under the old one in a
  # single transaction: every pending password reset request is invalidated and
  # every editor session except +keep_session+ is deleted. Returns false (and
  # leaves sessions and reset requests untouched) when the password is invalid.
  def change_password(new_password, keep_session: nil)
    self.password = new_password
    transaction do
      save!
      editor_password_resets.where(used_at: nil).update_all(used_at: Time.current)
      sessions = editor_sessions
      sessions = sessions.where.not(id: keep_session.id) if keep_session
      sessions.delete_all
    end
    true
  rescue ActiveRecord::RecordInvalid
    false
  end

  private

  def normalize_email
    self.email = email&.downcase&.strip
  end
end
