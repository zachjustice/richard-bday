class SessionsController < ApplicationController
  allow_unauthenticated_access only: %i[ new create resume lookup destroy ]
  rate_limit to: 10, within: 3.minutes, only: [ :create, :new ], with: -> { redirect_to new_session_url, alert: "Try again later." }

  def new
    session_id = cookies.signed[:player_session_id]
    if session_id && curr_session = Session.find_by(id: session_id)
      @room = curr_session.user&.room
      @hosting = curr_session.user&.creator?
    end
  end

  def resume
    # Disable resume endpoint in production
    raise ActionController::RoutingError, "Not Found" if Rails.env.production?

    # check for current session before allowing user to start a new session.
    # i.e. if user hits back or revisits this page.
    code = params[:code]&.downcase
    room = Room.find_by(code: code)
    if room.nil?
      return redirect_to new_session_path
    end

    user = User.find_by(name: params[:name], room_id: room.id)
    if user.nil?
      return redirect_to new_session_path
    end

    session[:user_id] = user.id
    @current_user = user
    @current_room = room
    start_new_session_for user
    redirect_to after_authentication_url
  end

  def create
    # Get room
    session_id = cookies.signed[:player_session_id]
    code = params[:code]&.downcase
    if session_id && curr_session = Session.find_by(id: session_id)
      room = curr_session.user.room
      if room.code == code
        if curr_session.user.creator?
          return redirect_to room_status_path(room), notice: "You're hosting this game. To play, join from another browser or device."
        end

        return redirect_to after_authentication_url
      end
    end

    room = Room.find_by(code: code)
    if room.nil?
      return redirect_to new_session_path, alert: "Wrong room code."
    end

    if user = User.find_by(name: params[:name], room_id: room.id)
      return redirect_to new_session_path
    end

    if params[:join_as_audience]
      user_role = User::AUDIENCE
    else
      current_users = User.players.where(room_id: room.id).count
      # The first user to join the room is the navigator. They are allowed to press the "next" button to advance rounds and change settings.
      user_role = current_users == 0 ? User::NAVIGATOR : User::PLAYER
    end
    user = User.new(name: params[:name], room_id: room.id, role: user_role)

    if user.save
      session[:user_id] = user.id
      @current_user = user
      @current_room = room
      start_new_session_for user
      redirect_to after_authentication_url
    else
      error_message = user.errors[:base].first || "Unable to join room"
      redirect_to new_session_path, alert: error_message
    end
  end

  def lookup
    room = Room.find_by(code: params[:code].downcase)
    if room
      redirect_to new_session_path(code: room.code.upcase)
    else
      redirect_to new_session_path, alert: "Room not found."
    end
  end

  def destroy
    # Logout is reachable without a live session so a stale or orphaned cookie
    # is still cleared; resume first so the ActionCable connection is dropped.
    resume_session
    terminate_session
    redirect_to new_session_path
  end
end
