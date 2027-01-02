class EditorEmailChange < ApplicationRecord
  include Tokenable

  belongs_to :editor

  EXPIRY_DURATION = 24.hours

  validates :token_digest, presence: true, uniqueness: true
  validates :new_email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :expires_at, presence: true

  before_validation :set_expiration, on: :create
  before_validation :normalize_new_email

  # Creates a replacement request. Earlier pending links are retired only when
  # the replacement itself is saved, so an invalid request leaves them usable.
  def self.create_with_token(editor:, new_email:)
    token = generate_token
    email_change = new(
      editor: editor,
      new_email: new_email,
      token_digest: digest(token)
    )

    saved = false
    transaction do
      raise ActiveRecord::Rollback unless email_change.valid?

      where(editor: editor, used_at: nil).update_all(used_at: Time.current)
      saved = email_change.save
      raise ActiveRecord::Rollback unless saved
    end

    saved ? [ email_change, token ] : [ email_change, nil ]
  end

  def self.find_by_token(token)
    return nil if token.blank?
    find_by(token_digest: digest(token))
  end

  def valid_for_use?
    !expired? && !used?
  end

  def expired?
    expires_at < Time.current
  end

  def used?
    used_at.present?
  end

  def mark_used!
    update!(used_at: Time.current)
  end

  # Applies the change in one transaction. The link is claimed with a
  # conditional update so only one confirmation (or replacement) can win; the
  # email write and session retirement happen only for the winner and roll back
  # together if the email cannot be written.
  #
  # Returns :confirmed, :unavailable (expired, used or replaced) or :email_taken.
  def confirm!
    result = :unavailable

    transaction do
      now = Time.current
      claimed = self.class.where(id: id, used_at: nil)
                  .where("expires_at > ?", now)
                  .update_all(used_at: now, updated_at: now)
      raise ActiveRecord::Rollback unless claimed == 1

      target = Editor.find(editor_id)
      target.email = new_email
      unless target.save
        result = :email_taken
        raise ActiveRecord::Rollback
      end

      self.class.where(editor_id: editor_id, used_at: nil).update_all(used_at: now, updated_at: now)
      target.editor_sessions.delete_all
      self.used_at = now
      result = :confirmed
    end

    result
  rescue ActiveRecord::RecordNotUnique
    :email_taken
  end

  private

  def set_expiration
    self.expires_at ||= EXPIRY_DURATION.from_now
  end

  def normalize_new_email
    self.new_email = new_email&.downcase&.strip
  end
end
