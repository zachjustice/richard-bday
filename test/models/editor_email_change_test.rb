require "test_helper"

class EditorEmailChangeTest < ActiveSupport::TestCase
  setup do
    @editor = editors(:one)
  end

  test "create_with_token generates valid token" do
    email_change, token = EditorEmailChange.create_with_token(
      editor: @editor,
      new_email: "new@example.com"
    )

    assert email_change.persisted?
    assert_not_nil token
    assert_equal "new@example.com", email_change.new_email
  end

  test "create_with_token invalidates previous pending requests" do
    first_change, _ = EditorEmailChange.create_with_token(
      editor: @editor,
      new_email: "first@example.com"
    )

    second_change, _ = EditorEmailChange.create_with_token(
      editor: @editor,
      new_email: "second@example.com"
    )

    assert first_change.reload.used?
    assert_not second_change.reload.used?
  end

  test "find_by_token finds correct record" do
    email_change, token = EditorEmailChange.create_with_token(
      editor: @editor,
      new_email: "new@example.com"
    )

    found = EditorEmailChange.find_by_token(token)
    assert_equal email_change, found
  end

  test "find_by_token returns nil for blank token" do
    assert_nil EditorEmailChange.find_by_token("")
    assert_nil EditorEmailChange.find_by_token(nil)
  end

  test "valid_for_use returns true for fresh token" do
    email_change, _ = EditorEmailChange.create_with_token(
      editor: @editor,
      new_email: "new@example.com"
    )

    assert email_change.valid_for_use?
  end

  test "expired returns true after expiry duration" do
    email_change, _ = EditorEmailChange.create_with_token(
      editor: @editor,
      new_email: "new@example.com"
    )
    email_change.update!(expires_at: 1.hour.ago)

    assert email_change.expired?
    assert_not email_change.valid_for_use?
  end

  test "normalizes new_email to lowercase" do
    email_change, _ = EditorEmailChange.create_with_token(
      editor: @editor,
      new_email: "  NEW@EXAMPLE.COM  "
    )

    assert_equal "new@example.com", email_change.new_email
  end

  test "validates new_email format" do
    email_change = EditorEmailChange.new(
      editor: @editor,
      new_email: "not-an-email",
      token_digest: EditorEmailChange.digest("test")
    )

    assert_not email_change.valid?
    assert email_change.errors[:new_email].any?
  end

  test "validates new_email presence" do
    email_change = EditorEmailChange.new(
      editor: @editor,
      new_email: nil,
      token_digest: EditorEmailChange.digest("test")
    )

    assert_not email_change.valid?
    assert email_change.errors[:new_email].any?
  end

  test "invalid replacement leaves the previous link usable" do
    first_change, first_token = EditorEmailChange.create_with_token(
      editor: @editor,
      new_email: "first@example.com"
    )

    rejected, token = EditorEmailChange.create_with_token(
      editor: @editor,
      new_email: "not-an-email"
    )

    assert_nil token
    assert_not rejected.persisted?
    assert rejected.errors[:new_email].any?
    assert first_change.reload.valid_for_use?
    assert_equal first_change, EditorEmailChange.find_by_token(first_token)
    assert_equal :confirmed, first_change.confirm!
    assert_equal "first@example.com", @editor.reload.email
  end

  test "confirm! updates email, retires sessions and other pending links" do
    email_change, _ = EditorEmailChange.create_with_token(editor: @editor, new_email: "new@example.com")
    other = EditorEmailChange.create!(editor: @editor, new_email: "other@example.com",
                                      token_digest: EditorEmailChange.digest("other"))
    assert @editor.editor_sessions.exists?

    assert_equal :confirmed, email_change.confirm!

    assert_equal "new@example.com", @editor.reload.email
    assert email_change.reload.used?
    assert other.reload.used?
    assert_not @editor.editor_sessions.exists?
  end

  test "only one of two concurrently loaded confirmations commits" do
    email_change, token = EditorEmailChange.create_with_token(editor: @editor, new_email: "new@example.com")
    first = EditorEmailChange.find_by_token(token)
    second = EditorEmailChange.find_by_token(token)
    assert first.valid_for_use?
    assert second.valid_for_use?

    assert_equal :confirmed, first.confirm!
    session_after_confirm = @editor.editor_sessions.create!(ip_address: "127.0.0.1", user_agent: "test")

    assert_equal :unavailable, second.confirm!
    assert EditorSession.exists?(session_after_confirm.id), "losing confirmation must not retire sessions"
    assert email_change.reload.used?
  end

  test "link replaced after being loaded cannot confirm" do
    email_change, token = EditorEmailChange.create_with_token(editor: @editor, new_email: "first@example.com")
    stale = EditorEmailChange.find_by_token(token)
    original_email = @editor.email

    EditorEmailChange.create_with_token(editor: @editor, new_email: "second@example.com")

    assert_no_difference -> { @editor.editor_sessions.count } do
      assert_equal :unavailable, stale.confirm!
    end
    assert_equal original_email, @editor.reload.email
    assert email_change.reload.used?
  end

  test "confirm! rolls back claim and keeps sessions when email was taken" do
    email_change, _ = EditorEmailChange.create_with_token(editor: @editor, new_email: "taken@example.com")
    editors(:two).update!(email: "taken@example.com")
    original_email = @editor.email

    assert_no_difference -> { @editor.editor_sessions.count } do
      assert_equal :email_taken, email_change.confirm!
    end
    assert_equal original_email, @editor.reload.email
    assert_not email_change.reload.used?
  end

  test "confirm! refuses expired link" do
    email_change, _ = EditorEmailChange.create_with_token(editor: @editor, new_email: "new@example.com")
    email_change.update!(expires_at: 1.minute.ago)

    assert_no_difference -> { @editor.editor_sessions.count } do
      assert_equal :unavailable, email_change.confirm!
    end
    assert_not email_change.reload.used?
  end
end
