require "test_helper"
require "minitest/stub_any_instance"

class EditorPasswordsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @editor = editors(:one)
    @editor_session = editor_sessions(:one)
  end

  test "requires editor authentication" do
    patch editor_password_path, params: {
      current_password: "password123",
      new_password: "newpassword123",
      new_password_confirmation: "newpassword123"
    }
    assert_redirected_to editor_login_path
  end

  test "updates password with valid params" do
    sign_in_as_editor(@editor_session)

    patch editor_password_path, params: {
      current_password: "password123",
      new_password: "newpassword456",
      new_password_confirmation: "newpassword456"
    }

    assert_redirected_to editor_settings_path
    assert_equal "Your password has been updated.", flash[:notice]
    assert @editor.reload.authenticate("newpassword456")
  end

  test "rejects a settings change when a reset redeems after authentication" do
    sign_in_as_editor(@editor_session)
    settings_session = @editor.editor_sessions.order(:id).last
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    reset_result = nil

    Editor.stub_any_instance(:authenticate, ->(candidate) {
      authenticated = BCrypt::Password.new(password_digest).is_password?(candidate)
      reset_result = reset.redeem("resetpassword456") if authenticated
      authenticated ? self : false
    }) do
      patch editor_password_path, params: {
        current_password: "password123",
        new_password: "settingspassword456",
        new_password_confirmation: "settingspassword456"
      }
    end

    assert_equal :redeemed, reset_result
    assert_response :unprocessable_entity
    assert_select ".alert-message", /no longer valid/i
    assert @editor.reload.authenticate("resetpassword456")
    assert_not @editor.authenticate("settingspassword456")
    assert_not EditorSession.exists?(settings_session.id)
    assert reset.reload.used?
  end

  test "rejects incorrect current password" do
    sign_in_as_editor(@editor_session)

    patch editor_password_path, params: {
      current_password: "wrongpassword",
      new_password: "newpassword456",
      new_password_confirmation: "newpassword456"
    }

    assert_response :unprocessable_entity
    assert_select ".alert-message", "Current password is incorrect."
    assert @editor.reload.authenticate("password123")
  end

  test "rejects mismatched new passwords" do
    sign_in_as_editor(@editor_session)

    patch editor_password_path, params: {
      current_password: "password123",
      new_password: "newpassword456",
      new_password_confirmation: "different789"
    }

    assert_response :unprocessable_entity
    assert_select ".alert-message", "New passwords don't match."
    assert @editor.reload.authenticate("password123")
  end

  test "rejects blank new password" do
    sign_in_as_editor(@editor_session)

    patch editor_password_path, params: {
      current_password: "password123",
      new_password: "",
      new_password_confirmation: ""
    }

    assert_response :unprocessable_entity
    assert_select ".alert-message", "New password can't be blank."
  end

  test "rejects short new password" do
    sign_in_as_editor(@editor_session)

    patch editor_password_path, params: {
      current_password: "password123",
      new_password: "short",
      new_password_confirmation: "short"
    }

    assert_response :unprocessable_entity
    assert_select ".alert-message", /too short/i
    assert @editor.reload.authenticate("password123")
  end

  test "sends notification email on success" do
    sign_in_as_editor(@editor_session)

    assert_enqueued_email_with EditorMailer, :password_changed, args: [ @editor ] do
      patch editor_password_path, params: {
        current_password: "password123",
        new_password: "newpassword456",
        new_password_confirmation: "newpassword456"
      }
    end
  end

  test "signs out other sessions and keeps the current one" do
    sign_in_as_editor(@editor_session)
    current_session = @editor.editor_sessions.order(:id).last
    assert_not_equal @editor_session, current_session

    patch editor_password_path, params: {
      current_password: "password123",
      new_password: "newpassword456",
      new_password_confirmation: "newpassword456"
    }

    assert_redirected_to editor_settings_path
    assert_not EditorSession.exists?(@editor_session.id)
    assert_equal [ current_session.id ], @editor.editor_sessions.pluck(:id)

    get editor_settings_path
    assert_response :success
  end

  test "invalidates pending password reset links" do
    reset, token = EditorPasswordReset.create_with_token(editor: @editor)
    sign_in_as_editor(@editor_session)

    patch editor_password_path, params: {
      current_password: "password123",
      new_password: "newpassword456",
      new_password_confirmation: "newpassword456"
    }

    assert reset.reload.used?
    patch editor_reset_password_path(token: token), params: { password: "attackerpass1" }
    assert_match /Invalid or expired/, flash[:alert]
    assert @editor.reload.authenticate("newpassword456")
  end

  test "rejected new password keeps sessions and pending reset links" do
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    sign_in_as_editor(@editor_session)
    session_ids = @editor.editor_sessions.pluck(:id).sort

    patch editor_password_path, params: {
      current_password: "password123",
      new_password: "short",
      new_password_confirmation: "short"
    }

    assert_response :unprocessable_entity
    assert_equal session_ids, @editor.editor_sessions.pluck(:id).sort
    assert reset.reload.valid_for_use?
  end
end
