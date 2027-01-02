class Editor < ApplicationRecord
  has_secure_password
  # Prompts require a creator and may already be dealt into games, so they can
  # be neither nullified nor destroyed with their editor. Deleting an editor
  # who still owns prompts is refused; declared first so nothing else is
  # touched when the refusal happens.
  has_many :prompts, foreign_key: :creator_id, dependent: :restrict_with_error, inverse_of: :creator
  has_many :editor_sessions, dependent: :destroy
  has_many :editor_password_resets, dependent: :destroy
  has_many :editor_email_changes, dependent: :destroy
  has_one :editor_invitation, dependent: :nullify
  has_many :stories, foreign_key: :author_id, dependent: :nullify, inverse_of: :author

  validates :username, presence: true, uniqueness: true
  validates :username, length: { minimum: 3, maximum: 30 }
  validates :password, length: { minimum: 8 }, if: -> { password.present? }
  validates :email, presence: true, uniqueness: { message: "is already registered" }
  validates :email, format: { with: URI::MailTo::EMAIL_REGEXP, message: "must be valid" }

  before_validation :normalize_email

  # Changes the password and retires pending resets and other sessions in one
  # transaction. Settings changes supply the digest they authenticated and the
  # session to keep; both must still be current when the password is written.
  def change_password(new_password, keep_session: nil, expected_password_digest: nil)
    self.password = new_password
    changed = false

    transaction do
      if expected_password_digest
        raise ActiveRecord::RecordInvalid, self unless valid?

        updated = self.class.where(id: id, password_digest: expected_password_digest)
                    .update_all(password_digest: password_digest, updated_at: Time.current)
        session_exists = keep_session && editor_sessions.where(id: keep_session.id).exists?
        unless updated == 1 && session_exists
          errors.add(:base, "Current password or session is no longer valid.")
          raise ActiveRecord::Rollback
        end
      else
        save!
      end

      editor_password_resets.where(used_at: nil).update_all(used_at: Time.current)
      sessions = editor_sessions
      sessions = sessions.where.not(id: keep_session.id) if keep_session
      sessions.delete_all
      changed = true
    end

    changed
  rescue ActiveRecord::RecordInvalid
    false
  end

  private

  def normalize_email
    self.email = email&.downcase&.strip
  end
end
