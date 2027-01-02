require "test_helper"

class AvatarsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    @room = @user.room
    resume_session_as(@room.code, @user.name)
  end

  test "update changes avatar successfully" do
    available = User.available_avatars(@room.id).first

    patch update_avatar_path, params: { avatar: available }, as: :turbo_stream

    assert_response :success
    @user.reload
    assert_equal available, @user.avatar
  end

  test "update fails with invalid avatar" do
    patch update_avatar_path, params: { avatar: "💀" }, as: :turbo_stream

    assert_response :success
    assert_includes response.body, "Invalid avatar selection"
  end

  test "update fails when avatar already taken" do
    other_user = User.create!(name: "OtherUser", room: @room, role: User::PLAYER)
    taken_avatar = other_user.avatar

    patch update_avatar_path, params: { avatar: taken_avatar }, as: :turbo_stream

    assert_response :success
    assert_includes response.body, "just taken"
  end

  test "losing a simultaneous claim keeps the winner and refreshes the loser's choices" do
    rival = User.create!(name: "Rival", room: @room, role: User::PLAYER)
    original = @user.reload.avatar
    contested = (User.available_avatars(@room.id) - [ rival.avatar ]).first

    # The rival commits the contested avatar after our uniqueness validation
    # has already passed, so only the database index can arbitrate.
    rival.update!(avatar: contested)
    ActiveRecord::Validations::UniquenessValidator.stub_any_instance(:validate_each, nil) do
      patch update_avatar_path, params: { avatar: contested }, as: :turbo_stream
    end

    assert_response :success
    assert_equal contested, rival.reload.avatar
    assert_equal original, @user.reload.avatar
    assert_includes response.body, "just taken"

    picker = Nokogiri::HTML(response.body).at_css("#avatar-picker")
    taken = JSON.parse(picker["data-avatar-carousel-taken-value"])
    assert_includes taken, contested
    assert_equal original, picker["data-avatar-carousel-current-value"]
    assert_equal User::AVATARS.index(contested), picker["data-avatar-carousel-index-value"].to_i
  end

  test "stale availability cannot claim a reserved avatar" do
    rival = User.create!(name: "Rival", room: @room, role: User::PLAYER)
    original = @user.reload.avatar

    patch update_avatar_path, params: { avatar: rival.avatar }, as: :turbo_stream

    assert_response :success
    assert_equal original, @user.reload.avatar
    assert_equal 1, User.where(room: @room, avatar: rival.avatar).count
  end

  test "audience members cannot claim a player avatar" do
    end_session
    viewer = User.create!(name: "Viewer", room: @room, role: User::AUDIENCE)
    resume_session_as(@room.code, viewer.name)

    patch update_avatar_path, params: { avatar: @user.avatar }, as: :turbo_stream

    assert_response :success
    assert_includes response.body, "Only players"
    assert_equal User::AUDIENCE_AVATAR, viewer.reload.avatar
  end

  test "update requires authentication" do
    end_session

    patch update_avatar_path, params: { avatar: User::AVATARS.first }, as: :turbo_stream

    assert_redirected_to new_session_path
  end
end
