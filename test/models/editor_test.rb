require "test_helper"

class EditorTest < ActiveSupport::TestCase
  test "email normalization downcases and strips whitespace" do
    editor = Editor.new(
      username: "normtest",
      email: "  TEST@EXAMPLE.COM  ",
      password: "password123",
      password_confirmation: "password123"
    )
    editor.valid?
    assert_equal "test@example.com", editor.email
  end

  test "change_password retires other sessions and pending resets but keeps the given session" do
    editor = editors(:one)
    kept = editor.editor_sessions.create!(user_agent: "Kept", ip_address: "127.0.0.1")
    other = editor_sessions(:one)
    reset, _token = EditorPasswordReset.create_with_token(editor: editor)

    assert editor.change_password("newpassword456", keep_session: kept)

    assert editor.reload.authenticate("newpassword456")
    assert EditorSession.exists?(kept.id)
    assert_not EditorSession.exists?(other.id)
    assert reset.reload.used?
  end

  test "settings change fails when its session has been retired" do
    editor = editors(:one)
    kept = editor.editor_sessions.create!(user_agent: "Retired", ip_address: "127.0.0.1")
    other = editor_sessions(:one)
    reset, _token = EditorPasswordReset.create_with_token(editor: editor)
    authenticated_digest = editor.password_digest
    kept.destroy!

    assert_not editor.change_password("newpassword456", keep_session: kept,
      expected_password_digest: authenticated_digest)

    assert_includes editor.errors.full_messages.join(" "), "session is no longer valid"
    assert editor.reload.authenticate("password123")
    assert EditorSession.exists?(other.id)
    assert reset.reload.valid_for_use?
  end

  test "change_password with an invalid password changes nothing" do
    editor = editors(:one)
    reset, _token = EditorPasswordReset.create_with_token(editor: editor)
    session_count = editor.editor_sessions.count

    assert_not editor.change_password("short")

    assert editor.errors[:password].any?
    assert editors(:one).reload.authenticate("password123")
    assert_equal session_count, editor.editor_sessions.count
    assert reset.reload.valid_for_use?
  end
end
