require "test_helper"
require "minitest/mock"

class EditorPasswordResetsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @editor = editors(:one)
  end

  # create (forgot password) tests

  test "forgot password with existing email sends reset email" do
    assert_enqueued_email_with EditorMailer, :password_reset, args: ->(args) { args.first == @editor } do
      post editor_forgot_password_path, params: { email: @editor.email }
    end

    assert_redirected_to editor_login_path
    assert_match /reset instructions/, flash[:notice]
  end

  test "forgot password with nonexistent email shows same success message" do
    post editor_forgot_password_path, params: { email: "nobody@example.com" }

    assert_redirected_to editor_login_path
    assert_match /reset instructions/, flash[:notice]
  end

  test "per-email rate limit exceeded rejects with message" do
    # Create 3 recent resets to trigger per-email rate limit
    3.times do
      EditorPasswordReset.create_with_token(editor: @editor)
    end

    post editor_forgot_password_path, params: { email: @editor.email }

    assert_redirected_to editor_forgot_password_path
    assert_match /Too many reset requests/, flash[:alert]
  end

  # edit (reset form) tests

  test "edit with valid token renders password reset form" do
    _reset, token = EditorPasswordReset.create_with_token(editor: @editor)

    get editor_reset_password_path(token: token)

    assert_response :success
  end

  test "edit with invalid token redirects" do
    get editor_reset_password_path(token: "bogus_token")

    assert_redirected_to editor_login_path
    assert_equal "Invalid reset link.", flash[:alert]
  end

  test "edit with expired token redirects" do
    reset, token = EditorPasswordReset.create_with_token(editor: @editor)
    reset.update!(expires_at: 1.hour.ago)

    get editor_reset_password_path(token: token)

    assert_redirected_to editor_login_path
    assert_match /expired/, flash[:alert]
  end

  test "edit with used token redirects" do
    reset, token = EditorPasswordReset.create_with_token(editor: @editor)
    reset.mark_used!

    get editor_reset_password_path(token: token)

    assert_redirected_to editor_login_path
    assert_match /already been used/, flash[:alert]
  end

  # update tests

  test "update with valid token updates password and destroys sessions" do
    _reset, token = EditorPasswordReset.create_with_token(editor: @editor)

    patch editor_reset_password_path(token: token), params: { password: "newpassword456" }

    assert_redirected_to editor_login_path
    assert_match /Password updated/, flash[:notice]
    assert @editor.reload.authenticate("newpassword456")
    assert_equal 0, @editor.editor_sessions.count
  end

  test "update with blank password re-renders with error" do
    _reset, token = EditorPasswordReset.create_with_token(editor: @editor)

    patch editor_reset_password_path(token: token), params: { password: "" }

    assert_response :unprocessable_entity
  end

  test "update with expired token redirects" do
    reset, token = EditorPasswordReset.create_with_token(editor: @editor)
    reset.update!(expires_at: 1.hour.ago)

    patch editor_reset_password_path(token: token), params: { password: "newpassword456" }

    assert_redirected_to editor_login_path
    assert_match /Invalid or expired/, flash[:alert]
    assert @editor.reload.authenticate("password123")
  end

  test "update with a used token after a successful reset is rejected" do
    _reset, token = EditorPasswordReset.create_with_token(editor: @editor)

    patch editor_reset_password_path(token: token), params: { password: "newpassword456" }
    assert_match /Password updated/, flash[:notice]

    patch editor_reset_password_path(token: token), params: { password: "otherpassword789" }

    assert_redirected_to editor_login_path
    assert_match /Invalid or expired/, flash[:alert]
    assert @editor.reload.authenticate("newpassword456")
  end

  test "update loses the race when the link is claimed after it was looked up" do
    reset, token = EditorPasswordReset.create_with_token(editor: @editor)
    stale_copy = EditorPasswordReset.find(reset.id)
    # Another request redeems the link between this request's lookup and claim.
    assert_equal :redeemed, reset.redeem("winnerpassword1")

    EditorPasswordReset.stub(:find_by_token, stale_copy) do
      patch editor_reset_password_path(token: token), params: { password: "loserpassword2" }
    end

    assert_redirected_to editor_login_path
    assert_match /Invalid or expired/, flash[:alert]
    assert @editor.reload.authenticate("winnerpassword1")
  end

  test "update with a rejected password keeps the link, password and sessions" do
    reset, token = EditorPasswordReset.create_with_token(editor: @editor)
    session_count = @editor.editor_sessions.count

    patch editor_reset_password_path(token: token), params: { password: "short" }

    assert_response :unprocessable_entity
    assert reset.reload.valid_for_use?
    assert @editor.reload.authenticate("password123")
    assert_equal session_count, @editor.editor_sessions.count
  end

  test "forgot password keeps the previous link when the new one cannot be issued" do
    first_reset, first_token = EditorPasswordReset.create_with_token(editor: @editor)

    assert_no_enqueued_emails do
      EditorPasswordReset.stub(:generate_token, first_token) do
        post editor_forgot_password_path, params: { email: @editor.email }
      end
    end

    assert_redirected_to editor_login_path
    assert first_reset.reload.valid_for_use?
  end
end
