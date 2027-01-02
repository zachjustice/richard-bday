require "test_helper"
require "minitest/mock"

class EditorInvitationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @invitation, @token = EditorInvitation.create_with_token(email: "neweditor@example.com")
  end

  test "show with valid token renders signup form" do
    get editor_signup_path(token: @token)

    assert_response :success
  end

  test "show with invalid token redirects with alert" do
    get editor_signup_path(token: "bogus_token")

    assert_redirected_to editor_login_path
    assert_equal "Invalid invitation link.", flash[:alert]
  end

  test "show with expired token redirects with message" do
    @invitation.update!(expires_at: 1.day.ago)

    get editor_signup_path(token: @token)

    assert_redirected_to editor_login_path
    assert_match /expired/, flash[:alert]
  end

  test "show with accepted token redirects with message" do
    @invitation.mark_accepted!(editors(:one))

    get editor_signup_path(token: @token)

    assert_redirected_to editor_login_path
    assert_match /already been used/, flash[:alert]
  end

  test "show with sending token redirects instead of showing signup form" do
    @invitation.update!(state: "sending")

    get editor_signup_path(token: @token)

    assert_redirected_to editor_login_path
    assert_equal "Invalid invitation link.", flash[:alert]
  end

  test "show with superseded token redirects instead of showing signup form" do
    @invitation.update!(state: "superseded")

    get editor_signup_path(token: @token)

    assert_redirected_to editor_login_path
    assert_equal "Invalid invitation link.", flash[:alert]
  end

  test "create with valid params creates editor and starts session" do
    assert_difference("Editor.count", 1) do
      post editor_signup_path(token: @token), params: {
        editor: {
          username: "new_editor",
          password: "securepassword123"
        }
      }
    end

    assert_redirected_to stories_path
    @invitation.reload
    assert @invitation.accepted?
  end

  test "create with invalid editor params re-renders with errors" do
    assert_no_difference("Editor.count") do
      post editor_signup_path(token: @token), params: {
        editor: {
          username: "",
          password: "securepassword123"
        }
      }
    end

    assert_response :unprocessable_entity
  end

  test "create with an expired token does not create an editor" do
    @invitation.update!(expires_at: 1.minute.ago)

    assert_no_difference("Editor.count") do
      post editor_signup_path(token: @token), params: {
        editor: { username: "late_editor", password: "securepassword123" }
      }
    end

    assert_redirected_to editor_login_path
    assert_equal "Invalid or expired invitation.", flash[:alert]
    assert_not @invitation.reload.accepted?
  end

  test "create with a superseded token after a resend does not create an editor" do
    EditorInvitation.invite(email: "neweditor@example.com")

    assert_no_difference("Editor.count") do
      post editor_signup_path(token: @token), params: {
        editor: { username: "old_link_editor", password: "securepassword123" }
      }
    end

    assert_redirected_to editor_login_path
  end

  test "create rolls back the account when accepting the invitation fails" do
    EditorInvitation.stub_any_instance(:mark_accepted!, ->(*) { raise ActiveRecord::RecordInvalid, EditorInvitation.new }) do
      assert_no_difference([ "Editor.count", "EditorSession.count" ]) do
        post editor_signup_path(token: @token), params: {
          editor: { username: "new_editor", password: "securepassword123" }
        }
      end
    end

    assert_response :unprocessable_entity
    assert_match "Your account could not be created", response.body
    assert_not @invitation.reload.accepted?

    post editor_signup_path(token: @token), params: {
      editor: { username: "new_editor", password: "securepassword123" }
    }
    assert_redirected_to stories_path
    assert @invitation.reload.accepted?
  end

  test "create shows an error when the email was registered after the invitation" do
    Editor.create!(username: "other_path", email: "neweditor@example.com", password: "password123")

    assert_no_difference("Editor.count") do
      post editor_signup_path(token: @token), params: {
        editor: { username: "new_editor", password: "securepassword123" }
      }
    end

    assert_response :unprocessable_entity
    assert_match "Email is already registered", response.body
    assert_not @invitation.reload.accepted?
  end
end
