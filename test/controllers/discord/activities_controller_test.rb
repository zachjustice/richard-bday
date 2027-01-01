require "test_helper"
require "minitest/mock"

class Discord::ActivitiesControllerTest < ActionDispatch::IntegrationTest
  test "launch renders without authentication" do
    get discord_activity_launch_path
    assert_response :success
  end

  test "root with frame_id serves launch page" do
    get "/?frame_id=abc123"
    assert_response :success
  end

  test "auth_callback creates room, creator, and player" do
    call_count = 0
    token_response = Net::HTTPOK.new("1.1", "200", "OK")
    token_response.instance_variable_set(:@read, true)
    token_response.body = { "access_token" => "discord_access_123" }.to_json

    user_response = Net::HTTPOK.new("1.1", "200", "OK")
    user_response.instance_variable_set(:@read, true)
    user_response.body = { "id" => "discord_user_1", "username" => "testuser", "global_name" => "Test User" }.to_json

    responses = [ token_response, user_response ]

    Net::HTTP.stub_any_instance(:request, ->(_req) { responses[call_count].tap { call_count += 1 } }) do
      # Creates room + creator + player
      assert_difference "Room.count", 1 do
        assert_difference "User.count", 2 do
          assert_difference "DiscordActivityToken.count", 1 do
            post discord_activity_auth_callback_path, params: {
              code: "valid_code",
              instance_id: "test-instance-new",
              channel_id: "test-channel-new"
            }, as: :json
          end
        end
      end

      assert_response :success
      data = response.parsed_body
      assert data["token"].present?
      assert_equal "discord_access_123", data["access_token"]
      assert_equal "Navigator", data["user"]["role"]
      assert_equal "Test User", data["user"]["name"]
      assert data["room"]["id"].present?

      room = Room.find(data["room"]["id"])
      assert room.is_discord_activity?
      assert_equal "test-instance-new", room.discord_instance_id

      player = User.find(data["user"]["id"])
      assert_equal "discord_user_1", player.discord_id
      assert_equal "testuser", player.discord_username
    end
  end

  test "auth_callback reuses existing room and player for same instance_id and discord_id" do
    room = Room.create!(
      code: Room.generate_unique_code,
      discord_instance_id: "test-instance-existing",
      discord_channel_id: "ch-123",
      is_discord_activity: true
    )
    User.create!(name: "Creator-#{room.code}", room_id: room.id, role: User::CREATOR)
    player = User.create!(
      name: "Existing Player",
      room_id: room.id,
      role: User::NAVIGATOR,
      discord_id: "discord_user_existing",
      discord_username: "existinguser"
    )

    call_count = 0
    token_response = Net::HTTPOK.new("1.1", "200", "OK")
    token_response.instance_variable_set(:@read, true)
    token_response.body = { "access_token" => "discord_access_456" }.to_json

    user_response = Net::HTTPOK.new("1.1", "200", "OK")
    user_response.instance_variable_set(:@read, true)
    user_response.body = { "id" => "discord_user_existing", "username" => "existinguser", "global_name" => "Existing Player" }.to_json

    responses = [ token_response, user_response ]

    Net::HTTP.stub_any_instance(:request, ->(_req) { responses[call_count].tap { call_count += 1 } }) do
      assert_no_difference "Room.count" do
        assert_no_difference "User.count" do
          post discord_activity_auth_callback_path, params: {
            code: "valid_code",
            instance_id: "test-instance-existing",
            channel_id: "ch-123"
          }, as: :json
        end
      end

      assert_response :success
      data = response.parsed_body
      assert_equal room.id, data["room"]["id"]
      assert_equal player.id, data["user"]["id"]
      assert_equal "Navigator", data["user"]["role"]
    end
  end

  test "second discord user gets Player role" do
    room = Room.create!(
      code: Room.generate_unique_code,
      discord_instance_id: "test-instance-roles",
      discord_channel_id: "ch-roles",
      is_discord_activity: true
    )
    User.create!(name: "Creator-#{room.code}", room_id: room.id, role: User::CREATOR)
    User.create!(
      name: "First Player",
      room_id: room.id,
      role: User::NAVIGATOR,
      discord_id: "discord_user_first",
      discord_username: "firstuser"
    )

    call_count = 0
    token_response = Net::HTTPOK.new("1.1", "200", "OK")
    token_response.instance_variable_set(:@read, true)
    token_response.body = { "access_token" => "discord_access_second" }.to_json

    user_response = Net::HTTPOK.new("1.1", "200", "OK")
    user_response.instance_variable_set(:@read, true)
    user_response.body = { "id" => "discord_user_second", "username" => "seconduser", "global_name" => "Second Player" }.to_json

    responses = [ token_response, user_response ]

    Net::HTTP.stub_any_instance(:request, ->(_req) { responses[call_count].tap { call_count += 1 } }) do
      assert_difference "User.count", 1 do
        post discord_activity_auth_callback_path, params: {
          code: "valid_code",
          instance_id: "test-instance-roles",
          channel_id: "ch-roles"
        }, as: :json
      end

      assert_response :success
      data = response.parsed_body
      assert_equal "Player", data["user"]["role"]
      assert_equal "Second Player", data["user"]["name"]
    end
  end

  test "auth_callback returns error for invalid code" do
    bad_response = Net::HTTPBadRequest.new("1.1", "400", "Bad Request")

    Net::HTTP.stub_any_instance(:request, bad_response) do
      post discord_activity_auth_callback_path, params: {
        code: "invalid_code",
        instance_id: "test-instance-123",
        channel_id: "test-channel-456"
      }, as: :json

      assert_response :unprocessable_entity
      assert_includes response.parsed_body["error"], "Failed"
    end
  end

  test "auth_callback revokes old tokens on reconnect" do
    room = Room.create!(
      code: Room.generate_unique_code,
      discord_instance_id: "test-instance-retoken",
      discord_channel_id: "ch-retoken",
      is_discord_activity: true
    )
    User.create!(name: "Creator-#{room.code}", room_id: room.id, role: User::CREATOR)
    player = User.create!(
      name: "Retoken Player",
      room_id: room.id,
      role: User::NAVIGATOR,
      discord_id: "discord_user_retoken",
      discord_username: "retokenuser"
    )
    old_token = DiscordActivityToken.create_for_user(player)

    call_count = 0
    token_response = Net::HTTPOK.new("1.1", "200", "OK")
    token_response.instance_variable_set(:@read, true)
    token_response.body = { "access_token" => "discord_access_789" }.to_json

    user_response = Net::HTTPOK.new("1.1", "200", "OK")
    user_response.instance_variable_set(:@read, true)
    user_response.body = { "id" => "discord_user_retoken", "username" => "retokenuser", "global_name" => "Retoken Player" }.to_json

    responses = [ token_response, user_response ]

    Net::HTTP.stub_any_instance(:request, ->(_req) { responses[call_count].tap { call_count += 1 } }) do
      post discord_activity_auth_callback_path, params: {
        code: "valid_code",
        instance_id: "test-instance-retoken",
        channel_id: "ch-retoken"
      }, as: :json
    end

    assert_response :success
    assert_nil DiscordActivityToken.find_by(id: old_token.id)
  end

  test "launch sets CSP frame-ancestors and removes X-Frame-Options" do
    get discord_activity_launch_path
    assert_response :success
    assert_nil response.headers["X-Frame-Options"]
    assert_includes response.headers["Content-Security-Policy"], "frame-ancestors"
    assert_includes response.headers["Content-Security-Policy"], "discord.com"
  end

  test "valid discord bearer token authenticates through regular controller" do
    room = Room.create!(code: Room.generate_unique_code, discord_instance_id: "bearer-test", discord_channel_id: "ch-1", is_discord_activity: true)
    user = User.create!(name: "BearerTestPlayer", room_id: room.id, role: User::NAVIGATOR, discord_id: "bearer_discord_id", discord_username: "beareruser")
    token_record = DiscordActivityToken.create_for_user(user)

    get show_room_path, headers: { "Authorization" => "Bearer #{token_record.token}" }
    assert_response :success
  end

  test "fake bearer token does not authenticate" do
    get show_room_path, headers: { "Authorization" => "Bearer fake_token" }
    assert_response :unauthorized
  end

  test "concurrent launches of a new instance converge on one room, creator, and player" do
    # Another launch commits the room, creator and player between our lookups
    # and our inserts: our find_by calls miss, then the inserts hit the unique
    # indexes.
    winner_room = Room.create!(code: Room.generate_unique_code, discord_instance_id: "race-instance",
                               discord_channel_id: "ch-race", is_discord_activity: true)
    User.create!(name: "Creator-#{winner_room.code}", room_id: winner_room.id, role: User::CREATOR)
    winner_player = User.create!(name: "Racer", room_id: winner_room.id, role: User::NAVIGATOR,
                                 discord_id: "discord_racer", discord_username: "racer")

    room_lookups = 0
    original_room_find_by = Room.method(:find_by)
    stale_room_find_by = lambda do |*args, **kwargs|
      room_lookups += 1
      room_lookups == 1 ? nil : original_room_find_by.call(*args, **kwargs)
    end

    player_lookups = 0
    original_user_find_by = User.method(:find_by)
    stale_user_find_by = lambda do |*args, **kwargs|
      if args.first.is_a?(Hash) && args.first.key?(:discord_id) || kwargs.key?(:discord_id)
        player_lookups += 1
        next nil if player_lookups == 1
      end
      original_user_find_by.call(*args, **kwargs)
    end

    stub_discord("discord_racer", "racer", "Racer") do
      Room.stub(:find_by, stale_room_find_by) do
        User.stub(:find_by, stale_user_find_by) do
          assert_no_difference [ "Room.count", "User.count" ] do
            post discord_activity_auth_callback_path,
                 params: { code: "c", instance_id: "race-instance", channel_id: "ch-race" }, as: :json
          end
        end
      end
    end

    assert_response :success
    assert_equal winner_room.id, response.parsed_body["room"]["id"]
    assert_equal winner_player.id, response.parsed_body["user"]["id"]
    assert_equal 1, User.creator.where(room: winner_room).count
    assert DiscordActivityToken.find_by_token(response.parsed_body["token"]).valid_token?
  end

  test "new activity room is created together with exactly one creator" do
    stub_discord("discord_fresh", "fresh", "Fresh") do
      post discord_activity_auth_callback_path,
           params: { code: "c", instance_id: "fresh-instance", channel_id: "ch-fresh" }, as: :json
    end

    assert_response :success
    room = Room.find(response.parsed_body["room"]["id"])
    assert_equal 1, User.creator.where(room: room).count
  end

  test "players joining an empty room at once keep a single navigator" do
    room = Room.create!(code: Room.generate_unique_code, discord_instance_id: "nav-race",
                        discord_channel_id: "ch-nav", is_discord_activity: true)
    User.create!(name: "Creator-#{room.code}", room_id: room.id, role: User::CREATOR)
    # First racer already committed as Navigator, but our count ran before it.
    first = User.create!(name: "First", room_id: room.id, role: User::NAVIGATOR,
                         discord_id: "nav_first", discord_username: "first")

    players_scope = User.players
    empty_count = Object.new
    def empty_count.where(*) = self
    def empty_count.count = 0

    stub_discord("nav_second", "second", "Second") do
      User.stub(:players, ->(*) { empty_count }) do
        post discord_activity_auth_callback_path,
             params: { code: "c", instance_id: "nav-race", channel_id: "ch-nav" }, as: :json
      end
    end

    assert_response :success
    assert_equal "Player", response.parsed_body["user"]["role"]
    assert_equal [ first.id ], players_scope.where(room: room, role: User::NAVIGATOR).pluck(:id)
  end

  test "different Discord users recover from a stale avatar and colliding display name" do
    room = Room.create!(code: Room.generate_unique_code, discord_instance_id: "avatar-race",
                        discord_channel_id: "ch-avatar", is_discord_activity: true)
    User.create!(name: "Creator-#{room.code}", room: room, role: User::CREATOR)
    first_avatar = User.available_avatars(room.id).first
    original_available = User.method(:available_avatars)
    availability_calls = 0

    User.stub(:available_avatars, lambda { |room_id|
      availability_calls += 1
      availability_calls <= 2 ? [ first_avatar ] : original_available.call(room_id)
    }) do
      [ "avatar_first", "avatar_second" ].each do |discord_id|
        stub_discord(discord_id, discord_id, "Same Name") do
          post discord_activity_auth_callback_path,
               params: { code: "c", instance_id: "avatar-race", channel_id: "ch-avatar" }, as: :json
        end
        assert_response :success
      end
    end

    players = User.where(room: room, discord_id: [ "avatar_first", "avatar_second" ]).order(:id)
    assert_equal 2, players.count
    assert_equal 2, players.pluck(:avatar).uniq.size
    assert_equal 2, players.pluck(:name).uniq.size
    assert_equal [ User::NAVIGATOR, User::PLAYER ], players.pluck(:role)
  end

  test "different instances retry a room code collision" do
    codes = [ "same", "same", "fresh" ]
    Room.stub(:generate_unique_code, ->(*) { codes.shift }) do
      [ "code-instance-one", "code-instance-two" ].each do |instance_id|
        stub_discord(instance_id, instance_id, instance_id) do
          post discord_activity_auth_callback_path,
               params: { code: "c", instance_id: instance_id, channel_id: "ch-code" }, as: :json
        end
        assert_response :success
      end
    end

    rooms = Room.where(discord_instance_id: [ "code-instance-one", "code-instance-two" ]).order(:id)
    assert_equal [ "same", "fresh" ], rooms.pluck(:code)
    assert_equal [ 1, 1 ], rooms.map { |room| User.creator.where(room: room).count }
  end

  private

  def stub_discord(discord_id, username, global_name, &block)
    token_response = Net::HTTPOK.new("1.1", "200", "OK")
    token_response.instance_variable_set(:@read, true)
    token_response.body = { "access_token" => "discord_access_#{discord_id}" }.to_json

    user_response = Net::HTTPOK.new("1.1", "200", "OK")
    user_response.instance_variable_set(:@read, true)
    user_response.body = { "id" => discord_id, "username" => username, "global_name" => global_name }.to_json

    responses = [ token_response, user_response ]
    call_count = 0
    Net::HTTP.stub_any_instance(:request, ->(_req) { responses[call_count].tap { call_count += 1 } }, &block)
  end
end

class Discord::ConcurrentActivitiesControllerTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  test "concurrent distinct launches recover from an avatar collision" do
    room = Room.create!(code: Room.generate_unique_code, discord_instance_id: "parallel-avatar-race",
                        discord_channel_id: "ch-parallel", is_discord_activity: true)
    User.create!(name: "Creator-#{room.code}", room: room, role: User::CREATOR)
    first_avatar = User.available_avatars(room.id).first
    original_available = User.method(:available_avatars)
    mutex = Mutex.new
    availability_calls = 0
    stale_availability = lambda do |room_id|
      call = mutex.synchronize { availability_calls += 1 }
      call <= 2 ? [ first_avatar ] : original_available.call(room_id)
    end
    discord_users = {
      "parallel-one" => { "id" => "parallel-one", "username" => "parallel-one", "global_name" => "Same Name" },
      "parallel-two" => { "id" => "parallel-two", "username" => "parallel-two", "global_name" => "Same Name" }
    }

    User.stub(:available_avatars, stale_availability) do
      Discord::ActivitiesController.stub_any_instance(:exchange_discord_code, ->(code) { { "access_token" => code } }) do
        Discord::ActivitiesController.stub_any_instance(:fetch_discord_user, ->(token) { discord_users.fetch(token) }) do
          responses = discord_users.keys.map do |discord_id|
            Thread.new do
              session = ActionDispatch::Integration::Session.new(Rails.application)
              session.post discord_activity_auth_callback_path,
                           params: { code: discord_id, instance_id: room.discord_instance_id, channel_id: room.discord_channel_id },
                           as: :json
              session.response
            end
          end.map(&:value)

          assert_equal [ 200, 200 ], responses.map(&:status)
          assert_equal 2, responses.map { |response| response.parsed_body.dig("user", "id") }.uniq.size
        end
      end
    end

    players = User.where(room: room, discord_id: discord_users.keys)
    assert_equal 2, players.count
    assert_equal 2, players.pluck(:avatar).uniq.size
    assert_equal 2, players.pluck(:name).uniq.size
  ensure
    if room&.persisted?
      user_ids = User.where(room: room).pluck(:id)
      DiscordActivityToken.where(user_id: user_ids).delete_all
      User.where(id: user_ids).delete_all
      room.delete
    end
  end
end
