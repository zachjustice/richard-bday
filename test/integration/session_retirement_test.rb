require "test_helper"

# Regression coverage for issue #76: logout and session retirement must end the
# intended player or editor session, and the two session kinds stay independent.
class SessionRetirementTest < ActionDispatch::IntegrationTest
  setup do
    @room_a = Room.create!(code: "rtra", status: RoomStatus::WaitingRoom)
    @room_b = Room.create!(code: "rtrb", status: RoomStatus::WaitingRoom)
    @editor = editors(:one)
  end

  def join(room, name)
    post "/session", params: { code: room.code, name: name }
    assert_redirected_to show_room_path
    Session.order(:id).last
  end

  def editor_login
    assert_difference "EditorSession.count", 1 do
      sign_in_as_editor(@editor)
    end
    EditorSession.order(:id).last
  end

  test "player logout removes the matching session record and cookie" do
    player_session = join(@room_a, "Logan")
    assert cookies[:player_session_id].present?

    assert_difference "Session.count", -1 do
      end_session
    end

    assert_redirected_to new_session_path
    assert_not Session.exists?(player_session.id)
    assert cookies[:player_session_id].blank?

    get show_room_path
    assert_redirected_to new_session_path
  end

  test "editor logout removes the matching editor session record and cookie" do
    editor_session = editor_login
    assert cookies[:editor_session_id].present?

    assert_difference "EditorSession.count", -1 do
      sign_out_editor
    end

    assert_redirected_to editor_login_path
    assert_not EditorSession.exists?(editor_session.id)
    assert cookies[:editor_session_id].blank?

    get stories_path
    assert_redirected_to editor_login_path
  end

  test "editor logout leaves the player session intact" do
    player_session = join(@room_a, "Pat")
    editor_session = editor_login

    assert_no_difference "Session.count" do
      sign_out_editor
    end

    assert_not EditorSession.exists?(editor_session.id)
    assert Session.exists?(player_session.id)
    assert cookies[:player_session_id].present?
    get show_room_path
    assert_response :success
  end

  test "player logout leaves the editor session intact" do
    player_session = join(@room_a, "Eddie")
    editor_session = editor_login

    assert_no_difference "EditorSession.count" do
      end_session
    end

    assert_not Session.exists?(player_session.id)
    assert EditorSession.exists?(editor_session.id)
    assert cookies[:editor_session_id].present?
    get stories_path
    assert_response :success
  end

  test "switching rooms retires the previous player session" do
    old_session = join(@room_a, "Sam")

    assert_no_difference "Session.count" do
      post "/session", params: { code: @room_b.code, name: "Sam" }
    end
    assert_redirected_to show_room_path

    new_session = Session.order(:id).last
    assert_not Session.exists?(old_session.id)
    assert_equal @room_b, new_session.user.room

    assert_difference "Session.count", -1 do
      end_session
    end
    assert_not Session.exists?(new_session.id)
    assert cookies[:player_session_id].blank?
  end

  test "creating a room retires the previous player session" do
    old_session = join(@room_a, "Hosty")

    assert_no_difference "Session.count" do
      post "/rooms/create"
    end

    assert_not Session.exists?(old_session.id)
    assert Session.order(:id).last.user.creator?
  end

  test "logging in again retires the previous editor session" do
    first = editor_login

    assert_no_difference "EditorSession.count" do
      sign_in_as_editor(@editor)
    end

    assert_not EditorSession.exists?(first.id)
  end

  test "logout with a stale cookie still clears the cookie" do
    player_session = join(@room_a, "Stale")
    player_session.destroy

    end_session
    assert_redirected_to new_session_path
    assert cookies[:player_session_id].blank?
  end
end
