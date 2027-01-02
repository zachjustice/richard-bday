require "test_helper"
require "minitest/mock"

class EditorPasswordResetTest < ActiveSupport::TestCase
  setup do
    @editor = editors(:one)
  end

  test "create_with_token invalidates previous unused resets" do
    first_reset, _token1 = EditorPasswordReset.create_with_token(editor: @editor)
    assert_nil first_reset.used_at

    _second_reset, _token2 = EditorPasswordReset.create_with_token(editor: @editor)
    assert_not_nil first_reset.reload.used_at
  end

  test "valid_for_use? returns true for fresh reset" do
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    assert reset.valid_for_use?
  end

  test "valid_for_use? returns false for expired reset" do
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    reset.update!(expires_at: 1.hour.ago)
    assert_not reset.valid_for_use?
  end

  test "valid_for_use? returns false for used reset" do
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    reset.mark_used!
    assert_not reset.valid_for_use?
  end

  test "mark_used! sets used_at" do
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    assert_nil reset.used_at
    reset.mark_used!
    assert_not_nil reset.reload.used_at
  end

  test "create_with_token keeps the previous request usable when issuance fails" do
    first_reset, first_token = EditorPasswordReset.create_with_token(editor: @editor)

    # Reusing the live token makes the new request fail its uniqueness check.
    failed_reset, failed_token = EditorPasswordReset.stub(:generate_token, first_token) do
      EditorPasswordReset.create_with_token(editor: @editor)
    end

    assert_nil failed_token
    assert_not failed_reset.persisted?
    assert first_reset.reload.valid_for_use?
    assert_equal first_reset, EditorPasswordReset.find_by_token(first_token)
  end

  test "redeem changes the password and retires sessions and other pending requests" do
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    other_reset = @editor.editor_password_resets.create!(token_digest: EditorPasswordReset.digest("other"))
    assert reset.valid_for_use?
    assert other_reset.valid_for_use?
    assert @editor.editor_sessions.exists?

    assert_equal :redeemed, reset.redeem("newpassword456")

    assert @editor.reload.authenticate("newpassword456")
    assert reset.used?
    assert reset.reload.used?
    assert other_reset.reload.used?
    assert_equal 0, @editor.editor_sessions.count
  end

  test "redeem succeeds only once for copies loaded before either redemption" do
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    first_copy = EditorPasswordReset.find(reset.id)
    second_copy = EditorPasswordReset.find(reset.id)
    assert second_copy.valid_for_use?

    assert_equal :redeemed, first_copy.redeem("firstpassword1")
    assert_equal :unavailable, second_copy.redeem("secondpassword2")

    @editor.reload
    assert @editor.authenticate("firstpassword1")
    assert_not @editor.authenticate("secondpassword2")
  end

  test "redeem with a rejected password leaves the request, password and sessions unchanged" do
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    session_count = @editor.editor_sessions.count

    assert_equal :invalid_password, reset.redeem("short")

    assert reset.editor.errors[:password].any?
    assert reset.reload.valid_for_use?
    assert @editor.reload.authenticate("password123")
    assert_equal session_count, @editor.editor_sessions.count
    assert_equal :redeemed, reset.redeem("newpassword456")
  end

  test "redeem rejects expired and used requests" do
    expired_reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    expired_reset.update!(expires_at: 1.minute.ago)
    assert_equal :unavailable, expired_reset.redeem("newpassword456")

    used_reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    used_reset.mark_used!
    assert_equal :unavailable, used_reset.redeem("newpassword456")

    assert @editor.reload.authenticate("password123")
    assert @editor.editor_sessions.exists?
  end
end
