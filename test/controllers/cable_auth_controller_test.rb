require "test_helper"

class CableAuthControllerTest < ActionDispatch::IntegrationTest
  test "returns cable token for valid activity token" do
    user = users(:one)
    activity_token = DiscordActivityToken.create_for_user(user)

    post cable_auth_path, headers: {
      "Authorization" => "Bearer #{activity_token.token}"
    }

    assert_response :success
    assert response.parsed_body["cable_token"].present?
  end

  test "returns unauthorized for invalid token" do
    post cable_auth_path, headers: {
      "Authorization" => "Bearer invalid_token"
    }

    assert_response :unauthorized
  end

  test "returns unauthorized for expired token" do
    user = users(:one)
    activity_token = DiscordActivityToken.create_for_user(user)
    activity_token.update!(expires_at: 1.hour.ago)

    post cable_auth_path, headers: {
      "Authorization" => "Bearer #{activity_token.token}"
    }

    assert_response :unauthorized
  end

  test "issues a fresh ticket on every request while the activity is valid" do
    activity_token = DiscordActivityToken.create_for_user(users(:one))
    headers = { "Authorization" => "Bearer #{activity_token.token}" }

    post cable_auth_path, headers: headers
    first = response.parsed_body["cable_token"]

    travel 23.hours do
      post cable_auth_path, headers: headers
      assert_response :success
      refute_equal first, response.parsed_body["cable_token"]
    end

    travel 25.hours do
      post cable_auth_path, headers: headers
      assert_response :unauthorized
    end
  end
end
