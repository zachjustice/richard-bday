class EditorPasswordReset < ApplicationRecord
  include Tokenable

  belongs_to :editor

  EXPIRY_DURATION = 1.hour

  validates :token_digest, presence: true, uniqueness: true
  validates :expires_at, presence: true

  before_validation :set_expiration, on: :create

  # Issues a new reset request and invalidates the editor's earlier pending
  # requests in one transaction. If the new request cannot be saved, the
  # earlier requests stay usable and the returned token is nil.
  def self.create_with_token(editor:)
    token = generate_token
    reset = new(editor: editor, token_digest: digest(token))

    transaction do
      where(editor: editor, used_at: nil).update_all(used_at: Time.current)
      reset.save!
    end
    [ reset, token ]
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    [ reset, nil ]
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

  # Claims this request and sets the editor's new password atomically. The
  # claim is a conditional UPDATE, so when the same link is submitted
  # concurrently only one submission succeeds. A rejected password rolls the
  # claim back so the link can be retried. On success all of the editor's
  # sessions and other pending reset requests are retired.
  #
  # Returns :redeemed, :unavailable (used, expired or claimed by a concurrent
  # request) or :invalid_password (see editor.errors).
  def redeem(new_password)
    result = :unavailable
    now = Time.current

    self.class.transaction do
      claimed = self.class.where(id: id, used_at: nil)
                  .where(expires_at: now..)
                  .update_all(used_at: now)
      raise ActiveRecord::Rollback unless claimed == 1

      unless editor.change_password(new_password)
        result = :invalid_password
        raise ActiveRecord::Rollback
      end

      result = :redeemed
    end

    self.used_at = now if result == :redeemed
    result
  end

  private

  def set_expiration
    self.expires_at ||= EXPIRY_DURATION.from_now
  end
end
