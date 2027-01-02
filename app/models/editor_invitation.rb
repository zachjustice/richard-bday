class EditorInvitation < ApplicationRecord
  include Tokenable

  belongs_to :editor, optional: true

  EXPIRY_DURATION = 3.days
  STATES = %w[sending pending superseded accepted].freeze

  # Outcome of sending an invitation. `token` is only present when the email
  # was handed to the mailer successfully.
  InviteResult = Struct.new(:invitation, :token, :error, keyword_init: true) do
    def success? = error.nil?
  end

  validates :email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :token_digest, presence: true, uniqueness: true
  validates :expires_at, presence: true
  validates :state, inclusion: { in: STATES }

  before_validation :set_expiration, on: :create

  scope :pending, -> { where(state: "pending").where("expires_at > ?", Time.current) }

  def self.create_with_token(email:, state: "pending")
    token = generate_token
    invitation = new(
      email: email.to_s.downcase.strip,
      token_digest: digest(token),
      state: state
    )
    invitation.save ? [ invitation, token ] : [ invitation, nil ]
  end

  def self.find_by_token(token)
    return nil if token.blank?
    find_by(token_digest: digest(token))
  end

  # The link is unusable while the email is being delivered. Finalization
  # locks the oldest invitation for this address, then any pending links,
  # before checking whether an account was created during delivery.
  def self.invite(email:)
    normalized = email.to_s.downcase.strip

    if Editor.exists?(email: normalized)
      return account_exists_result(new(email: normalized))
    end

    invitation, token = create_with_token(email: normalized, state: "sending")
    unless token
      return InviteResult.new(invitation: invitation, error: invitation.errors.full_messages.to_sentence)
    end

    begin
      EditorMailer.invitation(invitation, token).deliver_now
    rescue StandardError => e
      invitation.destroy
      Rails.logger.error("Editor invitation delivery failed for invitation #{invitation.id}: #{e.class}: #{e.message}")
      return InviteResult.new(invitation: invitation, error: "Delivery failed (#{e.class}: #{e.message})")
    end

    result = nil
    transaction do
      oldest = where(email: normalized).order(:id).first
      oldest.lock!
      previous = where(email: normalized, state: "pending").where.not(id: invitation.id).order(:id).to_a
      previous.each(&:lock!)
      invitation.lock! unless invitation.id == oldest.id

      if Editor.exists?(email: normalized)
        invitation.update!(state: "superseded")
        result = account_exists_result(invitation)
      else
        previous.each { |older| older.update!(state: "superseded") }
        invitation.update!(state: "pending")
        result = InviteResult.new(invitation: invitation, token: token)
      end
    end
    result
  end

  def self.account_exists_result(invitation)
    invitation.errors.add(:email, "already belongs to an editor")
    InviteResult.new(invitation: invitation, error: invitation.errors.full_messages.to_sentence)
  end
  private_class_method :account_exists_result

  def valid_for_use?
    state == "pending" && !expired?
  end

  def expired?
    expires_at <= Time.current
  end

  def accepted?
    state == "accepted"
  end

  def mark_accepted!(editor)
    update!(state: "accepted", accepted_at: Time.current, editor: editor)
  end

  # Creates the editor account and marks the invitation accepted in one
  # transaction. The invitation row is locked and re-checked so it can only
  # be redeemed once; if anything fails, neither the account nor the
  # acceptance is kept. Returns the editor; check `editor.persisted?`.
  def accept(username:, password:)
    editor = Editor.new(username: username, password: password, email: email)
    accepted = false

    begin
      transaction do
        lock!
        unless valid_for_use?
          editor.errors.add(:base, "This invitation is no longer valid.")
          raise ActiveRecord::Rollback
        end

        raise ActiveRecord::Rollback unless editor.save

        mark_accepted!(editor)
        accepted = true
      end
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.error("Editor invitation #{id} acceptance rolled back: #{e.class}: #{e.message}")
      editor.errors.add(:base, "Your account could not be created. Please try again.") if editor.errors.empty?
    end

    reload unless accepted
    editor
  end

  private

  def set_expiration
    self.expires_at ||= EXPIRY_DURATION.from_now
  end
end
