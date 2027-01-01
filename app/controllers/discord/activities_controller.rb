module Discord
  class ActivitiesController < ApplicationController
    allow_unauthenticated_access
    # Auth callback is the initial authentication step — no Bearer token or session
    # exists yet. The request is secured by the Discord OAuth code exchange instead.
    skip_forgery_protection only: :auth_callback
    # The launch page loads before Discord auth, so set_discord_iframe_headers (which
    # requires discord_authenticated?) won't fire. Must explicitly allow framing here.
    after_action :allow_discord_iframe, only: [ :launch ]

    # GET /discord - Entry point when Discord launches the activity
    def launch
      @client_id = Rails.application.credentials.dig(:discord, :client_id)
      render layout: "discord_activity"
    end

    # POST /discord/auth/callback - Exchange Discord auth code for app token
    def auth_callback
      code = params[:code]
      instance_id = params[:instance_id]
      channel_id = params[:channel_id]

      discord_token_response = exchange_discord_code(code)
      unless discord_token_response
        return render json: { error: "Failed to exchange code" }, status: :unprocessable_entity
      end

      access_token = discord_token_response["access_token"]

      discord_user = fetch_discord_user(access_token)
      unless discord_user
        return render json: { error: "Failed to fetch Discord user" }, status: :unprocessable_entity
      end

      room = find_or_create_activity_room(instance_id, channel_id)
      find_or_create_room_creator(room)
      player = find_or_create_discord_player(room, discord_user)

      player.discord_activity_tokens.where("expires_at > ?", Time.current).destroy_all
      activity_token = DiscordActivityToken.create_for_user(player)

      render json: {
        token: activity_token.token,
        access_token: access_token,
        cable_url: cable_url,
        user: { id: player.id, name: player.name, avatar: player.avatar, role: player.role },
        room: { id: room.id, code: room.code }
      }
    end

    private

    def allow_discord_iframe
      response.headers.delete("X-Frame-Options")
      response.headers["Content-Security-Policy"] = "frame-ancestors #{ApplicationController::DISCORD_FRAME_ANCESTORS.join(' ')}"
    end

    def exchange_discord_code(code)
      uri = URI("https://discord.com/api/oauth2/token")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = 5
      http.read_timeout = 10

      request = Net::HTTP::Post.new(uri)
      request.set_form_data(
        client_id: Rails.application.credentials.dig(:discord, :client_id),
        client_secret: Rails.application.credentials.dig(:discord, :client_secret),
        grant_type: "authorization_code",
        code: code
      )

      response = http.request(request)
      return nil unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED, JSON::ParserError => e
      Rails.logger.error("Discord token exchange failed: #{e.message}")
      nil
    end

    def cable_url
      host = request.host
      port = request.port
      scheme = request.ssl? ? "wss" : "ws"
      if port == 80 || port == 443
        "#{scheme}://#{host}/cable"
      else
        "#{scheme}://#{host}:#{port}/cable"
      end
    end

    def fetch_discord_user(access_token)
      uri = URI("https://discord.com/api/users/@me")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = 5
      http.read_timeout = 10

      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{access_token}"

      response = http.request(request)
      return nil unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED, JSON::ParserError => e
      Rails.logger.error("Discord user fetch failed: #{e.message}")
      nil
    end

    # Serialize player selection within a room so role, name and avatar are
    # chosen from the latest committed users. A conflicting insert can still
    # race with another writer, so retry with a fresh selection.
    def find_or_create_discord_player(room, discord_user)
      attempts = 0
      begin
        room.with_lock do
          existing = User.find_by(discord_id: discord_user["id"], room_id: room.id)
          return existing if existing

          player_count = User.players.where(room_id: room.id).count
          role = player_count == 0 ? User::NAVIGATOR : User::PLAYER

          player = User.create!(
            name: available_discord_name(room, discord_user),
            room_id: room.id,
            role: role,
            discord_id: discord_user["id"],
            discord_username: discord_user["username"]
          )
          settle_navigator(room, player)
        end
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => error
        existing = User.find_by(discord_id: discord_user["id"], room_id: room.id)
        return existing if existing

        if error.is_a?(ActiveRecord::RecordInvalid)
          conflicts = error.record.errors.details.values.flatten.any? { |detail| detail[:error] == :taken }
          raise unless conflicts
        end

        attempts += 1
        retry if attempts < User::AVATARS.size
        raise
      end
    end

    def available_discord_name(room, discord_user)
      base = (discord_user["global_name"].presence || discord_user["username"]).to_s.first(32)
      return base unless User.exists?(room_id: room.id, name: base)

      suffix = 2
      loop do
        ending = "-#{suffix}"
        candidate = "#{base.first(32 - ending.length)}#{ending}"
        return candidate unless User.exists?(room_id: room.id, name: candidate)
        suffix += 1
      end
    end

    # Two players who join an empty room simultaneously both see zero players
    # and claim Navigator. Keep only the earliest one.
    def settle_navigator(room, player)
      return player unless player.navigator?

      earlier_navigator = User.where(room_id: room.id, role: User::NAVIGATOR).where("id < ?", player.id).exists?
      player.update!(role: User::PLAYER) if earlier_navigator
      player
    end

    def find_or_create_room_creator(room)
      User.creator.find_by(room: room) ||
        User.create!(
          name: "Creator-#{room.code}",
          room_id: room.id,
          role: User::CREATOR
        )
    end

    def find_or_create_activity_room(instance_id, channel_id)
      room = Room.find_by(discord_instance_id: instance_id)
      return room if room

      # Create the room and its creator atomically so a launch that finds the
      # room never races another launch into creating a second creator.
      attempts = 0
      begin
        Room.transaction do
          room = Room.create!(
            code: Room.generate_unique_code,
            discord_instance_id: instance_id,
            discord_channel_id: channel_id,
            is_discord_activity: true
          )
          find_or_create_room_creator(room)
          room
        end
      rescue ActiveRecord::RecordNotUnique
        existing = Room.find_by(discord_instance_id: instance_id)
        return existing if existing

        # A different instance won the code. Generate another code in a new
        # transaction; the failed insert rolled back this transaction.
        attempts += 1
        retry if attempts < 10
        raise
      end
    end
  end
end
