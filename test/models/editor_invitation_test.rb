require "test_helper"
require "minitest/mock"

class EditorInvitationTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  test "valid_for_use? returns true for fresh invitation" do
    invitation, _token = EditorInvitation.create_with_token(email: "fresh@example.com")
    assert invitation.valid_for_use?
  end

  test "valid_for_use? returns false for expired invitation" do
    invitation, _token = EditorInvitation.create_with_token(email: "expired@example.com")
    invitation.update!(expires_at: 1.hour.ago)
    assert_not invitation.valid_for_use?
  end

  test "valid_for_use? returns false for accepted invitation" do
    invitation, _token = EditorInvitation.create_with_token(email: "accepted@example.com")
    editor = editors(:one)
    invitation.mark_accepted!(editor)
    assert_not invitation.valid_for_use?
  end

  # --- delivery and resend ---

  def failing_mailer
    delivery = Object.new
    def delivery.deliver_now = raise(Net::SMTPFatalError.new("550 mailbox unavailable"))
    ->(*) { delivery }
  end

  test "invite delivers the email and leaves a pending invitation" do
    result = nil
    assert_emails 1 do
      result = EditorInvitation.invite(email: "  Invitee@Example.com ")
    end

    assert result.success?
    assert result.token.present?
    assert_equal "invitee@example.com", result.invitation.email
    assert_equal result.invitation, EditorInvitation.find_by_token(result.token)
    assert result.invitation.reload.valid_for_use?
    assert_equal "pending", result.invitation.state
  end

  test "failed delivery removes the new invitation and keeps the earlier pending one" do
    earlier = EditorInvitation.invite(email: "invitee@example.com")

    result = nil
    EditorMailer.stub(:invitation, failing_mailer) do
      assert_no_difference "EditorInvitation.count" do
        result = EditorInvitation.invite(email: "invitee@example.com")
      end
    end

    assert_not result.success?
    assert_nil result.token
    assert_match(/Delivery failed/, result.error)
    assert_not EditorInvitation.exists?(result.invitation.id)
    assert earlier.invitation.reload.valid_for_use?
  end

  test "failed first delivery leaves no pending invitation" do
    EditorMailer.stub(:invitation, failing_mailer) do
      result = EditorInvitation.invite(email: "invitee@example.com")
      assert_not result.success?
    end

    assert_empty EditorInvitation.pending.where(email: "invitee@example.com")
  end

  test "resend retires the earlier pending link so only the newest works" do
    first = EditorInvitation.invite(email: "invitee@example.com")
    second = EditorInvitation.invite(email: "invitee@example.com")

    assert second.success?
    assert_not first.invitation.reload.valid_for_use?
    assert_equal "superseded", first.invitation.state
    assert second.invitation.reload.valid_for_use?
    assert_equal [ second.invitation ], EditorInvitation.pending.where(email: "invitee@example.com").to_a
  end

  test "resend supersedes earlier pending links when an account is created during delivery" do
    first = EditorInvitation.invite(email: "invitee@example.com")
    delivery = Object.new
    delivery.define_singleton_method(:deliver_now) do
      Editor.create!(username: "created_elsewhere", email: "invitee@example.com", password: "securepassword123")
    end

    result = nil
    EditorMailer.stub(:invitation, ->(*) { delivery }) do
      result = EditorInvitation.invite(email: "invitee@example.com")
    end

    assert_not result.success?
    assert_equal "superseded", result.invitation.reload.state
    assert_equal "superseded", first.invitation.reload.state
    assert_empty EditorInvitation.pending.where(email: "invitee@example.com")
  end

  test "resend cannot activate a new link when the old link is accepted during delivery" do
    first = EditorInvitation.invite(email: "invitee@example.com")
    delivery = Object.new
    delivery.define_singleton_method(:deliver_now) do
      sending = EditorInvitation.where(email: "invitee@example.com").order(:id).last
      raise "new invitation was activated before delivery" unless sending.state == "sending" && !sending.valid_for_use?
      accepted = first.invitation.accept(username: "invitee", password: "securepassword123")
      raise "old invitation was not accepted" unless accepted.persisted?
    end

    result = nil
    EditorMailer.stub(:invitation, ->(*) { delivery }) do
      result = EditorInvitation.invite(email: "invitee@example.com")
    end

    assert Editor.exists?(email: "invitee@example.com")
    assert_not result.success?
    assert_nil result.token
    assert_not result.invitation.reload.valid_for_use?
    assert_equal "superseded", result.invitation.state
    assert_empty EditorInvitation.pending.where(email: "invitee@example.com")
  end

  test "resend does not touch accepted invitations for the same email" do
    accepted = EditorInvitation.invite(email: "invitee@example.com").invitation
    accepted.mark_accepted!(editors(:one))
    accepted_expiry = accepted.reload.expires_at

    EditorInvitation.invite(email: "invitee@example.com")

    assert_equal accepted_expiry, accepted.reload.expires_at
  end

  test "invite refuses an email that already belongs to an editor" do
    result = nil
    assert_no_emails do
      assert_no_difference "EditorInvitation.count" do
        result = EditorInvitation.invite(email: editors(:one).email.upcase)
      end
    end

    assert_not result.success?
    assert_match(/already belongs to an editor/, result.error)
  end

  test "invite rejects an invalid email without sending" do
    assert_no_emails do
      result = EditorInvitation.invite(email: "not-an-email")
      assert_not result.success?
    end
  end

  # --- expiry ---

  test "invitation stops being usable once its expiry time passes" do
    invitation, _token = EditorInvitation.create_with_token(email: "edge@example.com")

    travel_to(invitation.expires_at - 1.second) { assert invitation.valid_for_use? }
    travel_to(invitation.expires_at, with_usec: true) do
      assert invitation.expired?
      assert_not invitation.valid_for_use?
      assert_not_includes EditorInvitation.pending, invitation
    end
    travel_to(invitation.expires_at + 1.second) do
      assert invitation.expired?
      assert_not invitation.valid_for_use?
      assert_not_includes EditorInvitation.pending, invitation
    end
  end

  test "accept refuses an expired invitation without creating an editor" do
    invitation, _token = EditorInvitation.create_with_token(email: "late@example.com")
    invitation.update!(expires_at: 1.minute.ago)

    editor = nil
    assert_no_difference "Editor.count" do
      editor = invitation.accept(username: "late_editor", password: "securepassword123")
    end

    assert_not editor.persisted?
    assert_includes editor.errors[:base], "This invitation is no longer valid."
    assert_not invitation.reload.accepted?
  end

  # --- acceptance ---

  test "accept creates the editor and marks the invitation accepted together" do
    invitation, _token = EditorInvitation.create_with_token(email: "new@example.com")

    editor = invitation.accept(username: "new_editor", password: "securepassword123")

    assert editor.persisted?
    assert_equal "new@example.com", editor.email
    invitation.reload
    assert invitation.accepted?
    assert_equal editor, invitation.editor
  end

  test "accept can only redeem an invitation once" do
    invitation, _token = EditorInvitation.create_with_token(email: "once@example.com")
    stale_copy = EditorInvitation.find(invitation.id)
    invitation.accept(username: "first_editor", password: "securepassword123")

    editor = nil
    assert_no_difference "Editor.count" do
      editor = stale_copy.accept(username: "second_editor", password: "securepassword123")
    end
    assert_not editor.persisted?
    assert_equal "first_editor", invitation.reload.editor.username
  end

  test "acceptance is rolled back when marking the invitation fails" do
    invitation, _token = EditorInvitation.create_with_token(email: "rollback@example.com")

    editor = nil
    invitation.stub(:mark_accepted!, ->(*) { raise ActiveRecord::RecordInvalid, invitation }) do
      assert_no_difference "Editor.count" do
        editor = invitation.accept(username: "rollback_editor", password: "securepassword123")
      end
    end

    assert_not editor.persisted?
    assert editor.errors[:base].any?
    assert_not Editor.exists?(username: "rollback_editor")
    invitation.reload
    assert_not invitation.accepted?
    assert_nil invitation.editor_id
    assert invitation.valid_for_use?, "a rolled-back acceptance should leave the invitation usable"

    retry_editor = invitation.accept(username: "rollback_editor", password: "securepassword123")
    assert retry_editor.persisted?
  end

  test "accept with invalid account details leaves the invitation pending" do
    invitation, _token = EditorInvitation.create_with_token(email: "invalid@example.com")

    editor = invitation.accept(username: "", password: "securepassword123")

    assert_not editor.persisted?
    assert editor.errors[:username].any?
    assert invitation.reload.valid_for_use?
  end

  test "accept reports an email that was registered after the invitation was sent" do
    invitation, _token = EditorInvitation.create_with_token(email: "taken@example.com")
    Editor.create!(username: "taken_elsewhere", email: "taken@example.com", password: "password123")

    editor = invitation.accept(username: "new_editor", password: "securepassword123")

    assert_not editor.persisted?
    assert_includes editor.errors.full_messages_for(:email), "Email is already registered"
    assert invitation.reload.valid_for_use?
  end
end
