class RoomsController < ApplicationController
  include ActionController::Live
  include GamePhaseNavigation

  # Raised inside a transition to roll back every write made so far.
  class TransitionFailed < StandardError; end

  # Phases in which no game is being played and a story can be picked.
  LOBBY_PHASES = [ RoomStatus::WaitingRoom, RoomStatus::StorySelection ].freeze
  # Phases that belong to a game and therefore need room.current_game.
  GAME_PHASES = [
    RoomStatus::Answering, RoomStatus::Voting, RoomStatus::Results,
    RoomStatus::FinalResults, RoomStatus::Credits
  ].freeze
  ENDGAME_PHASES = [ RoomStatus::FinalResults, RoomStatus::Credits ].freeze
  allow_unauthenticated_access only: %i[ _create create ]
  before_action :in_room?, except: %i[ _create create ]
  before_action :redirect_to_active_game, only: %i[ show waiting_for_new_game ]
  before_action :require_endgame_phase, only: %i[ story game_credits upload_story_image ]

  def initialize_room
    room = Room.find(params[:id])

    unless can_control_room?(room)
      flash[:alert] = "Only the room creator can initialize the game"
      return turbo_nav_or_redirect_to room_status_path(room)
    end

    moved = transition_room(room, from: LOBBY_PHASES) do
      room.update!(status: RoomStatus::StorySelection)
    end
    return reject_transition(room) unless moved

    status_data = RoomStatusService.new(room).call
    GamePhasesService.new(room).update_room_status_view("rooms/status/story_selection", status_data, true)

    respond_to do |format|
      format.turbo_stream do
        if discord_authenticated?
          render turbo_stream: turbo_stream.action(:navigate, room_status_path(room))
        else
          render turbo_stream: []
        end
      end
      format.html { turbo_nav_or_redirect_to room_status_path(room) }
    end
  end

  def start
    story = Story.find(params[:story])
    room = Room.find(params[:id])
    first_game_prompt_id = nil

    begin
      moved = transition_room(room, from: RoomStatus::StorySelection) do
        # Update voting style if provided
        if params[:room] && params[:room][:voting_style]
          room.update!(voting_style: params[:room][:voting_style])
        end

        game = Game.new(story: story, room: room)
        raise TransitionFailed, game.errors.full_messages.to_sentence unless game.save

        first_game_prompt_id = create_game_prompts(story, game).first&.id
        raise TransitionFailed, "this story has no blanks" unless first_game_prompt_id

        room.update!(current_game: game)
        advance_to_game_prompt!(room, first_game_prompt_id)
      end
    rescue TransitionFailed, ActiveRecord::RecordInvalid => e
      room.reload
      flash[:alert] = "Couldn't start game: #{e.message}"
      return turbo_nav_or_redirect_to room_status_path(room)
    end
    return reject_transition(room) unless moved

    broadcast_game_prompt_started(room, first_game_prompt_id)

    status_data = RoomStatusService.new(room).call
    GamePhasesService.new(room).update_room_status_view("rooms/status/answering", status_data)

    respond_to do |format|
      format.turbo_stream do
        if discord_authenticated?
          render turbo_stream: turbo_stream.action(:navigate, game_prompt_path(first_game_prompt_id))
        else
          render turbo_stream: []
        end
      end
      format.html { redirect_to controller: "rooms", action: "status", id: room.id }
    end
  end

  def update_settings
    room = Room.find(params[:id])

    unless can_control_room?(room)
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            "settings-form",
            partial: "rooms/settings/settings_error",
            locals: { error: "Only the room creator can update settings" }
          )
        end
      end
      return
    end

    if room.update(settings_params)
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            "settings-form",
            partial: "rooms/settings/settings_form",
            locals: { room: room, form_saved: true }
          )
        end
      end
    else
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            "settings-form",
            partial: "rooms/settings/settings_form",
            locals: { room: room, form_saved: false }
          )
        end
      end
    end
  end

  # Called by the user with the navigator role (first user to join room) to advance to the next prompt.
  # this calls needs to trigger updating the room status view, broadcast the next prompt or final results events, and redirect to the next prompt
  def next
    room = Room.find(params[:id])
    next_game_prompt_id = nil

    # Only Results may advance, and only from the round the request was made
    # on. A repeated click finds the room already in Answering (or
    # FinalResults); a delayed one (a double click, the host's auto-advance
    # timer racing the navigator) names a round that is no longer current.
    # Both are rejected instead of skipping a round.
    expected_game_prompt_id = params[:game_prompt_id].to_s
    moved = transition_room(room, from: RoomStatus::Results) do
      game = room.current_game
      raise ActiveRecord::Rollback unless game&.current_game_prompt
      raise ActiveRecord::Rollback unless game.current_game_prompt_id.to_s == expected_game_prompt_id

      next_game_prompt_id = GamePrompt.find_by(game_id: game.id, order: game.current_game_prompt.order + 1)&.id
      if next_game_prompt_id.nil?
        room.update!(status: RoomStatus::FinalResults)
      else
        advance_to_game_prompt!(room, next_game_prompt_id)
      end
    end
    return reject_transition(room) unless moved

    if next_game_prompt_id.nil?
      status_data = RoomStatusService.new(room).call
      GamePhasesService.new(room).update_room_status_view("rooms/status/final_results", status_data)

      room.broadcast_phase_navigation("/rooms/#{room.id}/story", version: @committed_phase_version)
      if @current_user&.role == User::CREATOR
        redirect_to room_status_path(room)
      else
        turbo_nav_or_redirect_to room_story_path(room)
      end
    else
      broadcast_game_prompt_started(room, next_game_prompt_id)
      status_data = RoomStatusService.new(room).call
      GamePhasesService.new(room).update_room_status_view("rooms/status/answering", status_data)

      # Nudge audience members who may still be on a previous voting page
      Turbo::StreamsChannel.broadcast_update_to(
        "rooms:#{room.id}:audience-nudge",
        target: "audience-nudge-notice",
        html: ApplicationController.render(partial: "shared/audience_nudge")
      )

      if @current_user&.role == User::CREATOR
        redirect_to room_status_path(room)
      else
        turbo_nav_or_redirect_to game_prompt_path(next_game_prompt_id)
      end
    end
  end

  def status
    room = Room.find(params[:id])
    unless can_view_status?(room)
      flash[:alert] = "Only the room creator can view this page"
      return turbo_nav_or_redirect_to root_path
    end

    status_data = RoomStatusService.new(room).call
    @status_data = status_data

    @room = status_data[:room]
    # Normally this is set by the session, but this is an unauthenticated page
    @current_room = status_data[:current_room]
    @users = status_data[:users]
    @status = status_data[:status]
    @total_game_prompts = status_data[:total_game_prompts]
    @game_prompt = status_data[:game_prompt]
    @answers = status_data[:answers]
    @users_with_submitted_answers = status_data[:users_with_submitted_answers]
    @votes = status_data[:votes]
    @users_with_vote = status_data[:users_with_vote]
    @votes_by_answer = status_data[:votes_by_answer]
    @winners = status_data[:winners]
    @winner = status_data[:winner]
    @story = status_data[:story]
  end

  def show
    @users = User.players.where(room_id: @current_room.id)
  end

  # GET /rooms/create -> rooms#create
  def create
  end

  # POST /rooms/create -> rooms#_create
  def _create
    room = Room.new(code: Room.generate_unique_code)

    if room.save
      # Create a temporary Creator user for the room creator
      creator_name = "Creator-#{room.code}"
      creator_user = User.new(
        name: creator_name,
        room_id: room.id,
        role: User::CREATOR
      )

      if creator_user.save
        start_new_session_for creator_user
        redirect_to controller: "rooms", action: "status", id: room.id
      else
        logger.error "Failed to create creator user: #{creator_user.errors.messages.to_json}"
        flash.notice = "Failed to create room: #{creator_user.errors.full_messages.to_json}"
        redirect_to controller: "rooms", action: "create"
      end
    else
      logger.error "Failed to create room: #{room.errors.messages.to_json}"
      flash.notice = "Failed to create room: #{room.errors.full_messages.to_json}"
      redirect_to controller: "rooms", action: "create"
    end
  end

  # called by the user with the navigator role (first user to join room) to end the game.
  def end_game
    current_room = Room.find(params[:id])
    moved = transition_room(current_room, from: GAME_PHASES) do
      current_room.current_game&.update!(current_game_prompt: nil)
      current_room.update!(status: RoomStatus::WaitingRoom, current_game: nil)
    end
    return reject_transition(current_room) unless moved

    current_room.broadcast_phase_navigation("/rooms/#{current_room.id}/waiting_for_new_game", version: @committed_phase_version)
    status_data = RoomStatusService.new(current_room).call
    GamePhasesService.new(current_room).update_room_status_view("rooms/status/waiting_room", status_data, true)
    if can_control_room?(current_room)
      redirect_to room_status_path(current_room)
    else
      turbo_nav_or_redirect_to waiting_for_new_game_path(current_room)
    end
  end

  def waiting_for_new_game
  end

  def story
    room = Room.find(params[:id])
    data = FinalStoryService.new(room.current_game).call
    @story_text = data[:story_text]
    @blank_id_to_answer_text = data[:blank_id_to_answer_text]
    @story_title = room.current_game.story.title
    @users = User.players.where(room_id: room.id).reject { |u| u.name.starts_with?("Creator-") }
    @room = room
  end

  def upload_story_image
    room = Room.find(params[:id])

    unless room.status.in?([ RoomStatus::FinalResults, RoomStatus::Credits ])
      return render json: { error: "Game is not in a shareable phase" }, status: :unprocessable_entity
    end

    image = params[:image]
    unless image.is_a?(ActionDispatch::Http::UploadedFile)
      return render json: { error: "No image provided" }, status: :unprocessable_entity
    end

    unless image.content_type == "image/png"
      return render json: { error: "Only PNG images are accepted" }, status: :unprocessable_entity
    end

    if image.size > 5.megabytes
      return render json: { error: "Image must be under 5MB" }, status: :unprocessable_entity
    end

    upload_dir = Rails.public_path.join("uploads", "stories")
    FileUtils.mkdir_p(upload_dir)

    filename = "#{room.id.to_i}-#{room.current_game_id.to_i}-#{SecureRandom.hex(8)}.png"
    filepath = upload_dir.join(filename)
    File.open(filepath, "wb") { |f| f.write(image.read) }

    render json: { image_url: "#{request.base_url}/uploads/stories/#{filename}" }
  end

  def game_credits
    room = Room.find(params[:id])
    data = CreditsService.new(room.current_game).call
    @podium = data[:podium]
    @most_swear_words = data[:most_swear_words]
    @most_characters = data[:most_characters]
    @best_efficiency = data[:best_efficiency]
    @most_spelling_mistakes = data[:most_spelling_mistakes]
    @slowest_player = data[:slowest_player]
    @audience_favorite = data[:audience_favorite]
    @users = User.players.where(room_id: room.id).reject { |u| u.name.starts_with?("Creator-") }
    @room = room
  end

  # Transition from FinalResults to Credits phase
  def show_credits
    room = Room.find(params[:id])
    moved = transition_room(room, from: ENDGAME_PHASES, require_game: true) do
      room.update!(status: RoomStatus::Credits)
    end
    return reject_transition(room) unless moved

    phases_service = GamePhasesService.new(room)
    status_data = RoomStatusService.new(room).call
    phases_service.update_room_status_view("rooms/status/credits", status_data, true)
    phases_service.broadcast_avatar_accolades

    room.broadcast_phase_navigation("/rooms/#{room.id}/game_credits", version: @committed_phase_version)

    # The navigator can miss the broadcast while the story page connects.
    # Reply directly as well. The host stays on its live status panel.
    respond_to do |format|
      if @current_user.navigator? && !discord_authenticated?
        format.turbo_stream { render turbo_stream: turbo_stream.action(:navigate, room_game_credits_path(room)) }
        format.html { redirect_to room_game_credits_path(room), status: :see_other }
      else
        format.turbo_stream { render turbo_stream: [] }
        format.html { redirect_to room_status_path(room) }
      end
    end
  end

  # Transition from Credits back to FinalResults phase
  def show_final_results
    room = Room.find(params[:id])
    moved = transition_room(room, from: ENDGAME_PHASES, require_game: true) do
      room.update!(status: RoomStatus::FinalResults)
    end
    return reject_transition(room) unless moved

    phases_service = GamePhasesService.new(room)
    status_data = RoomStatusService.new(room).call
    phases_service.update_room_status_view("rooms/status/final_results", status_data, true)
    phases_service.broadcast_avatar_accolades

    room.broadcast_phase_navigation("/rooms/#{room.id}/story", version: @committed_phase_version)

    respond_to do |format|
      format.turbo_stream { render turbo_stream: [] }
      format.html { redirect_to room_status_path(room) }
    end
  end

  # Start a new game from FinalResults or Credits. Web rooms return to the
  # WaitingRoom lobby; Discord activity rooms skip it and go straight to
  # StorySelection because the player group is already established. The
  # branch follows the room, not the requester, so the next phase is the same
  # whichever client presses the button.
  def start_new_game
    room = Room.find(params[:id])
    next_status = room.is_discord_activity? ? RoomStatus::StorySelection : RoomStatus::WaitingRoom

    moved = transition_room(room, from: ENDGAME_PHASES) do
      room.current_game&.update!(current_game_prompt: nil)
      room.update!(status: next_status, current_game: nil)
    end
    return reject_transition(room) unless moved

    if room.is_discord_activity?
      status_data = RoomStatusService.new(room).call
      GamePhasesService.new(room).update_room_status_view("rooms/status/story_selection", status_data, true)

      room.broadcast_phase_navigation("/rooms", version: @committed_phase_version)

      respond_to do |format|
        format.turbo_stream do
          if discord_authenticated?
            render turbo_stream: turbo_stream.action(:navigate, show_room_path)
          else
            render turbo_stream: []
          end
        end
        format.html do
          if can_control_room?(room) && !discord_authenticated?
            redirect_to room_status_path(room)
          else
            turbo_nav_or_redirect_to show_room_path
          end
        end
      end
    else
      # Navigate players to waiting screen
      room.broadcast_phase_navigation("/rooms/#{room.id}/waiting_for_new_game", version: @committed_phase_version)

      status_data = RoomStatusService.new(room).call
      GamePhasesService.new(room).update_room_status_view("rooms/status/waiting_room", status_data, true)

      respond_to do |format|
        format.turbo_stream { render turbo_stream: [] }
        format.html do
          if can_control_room?(room)
            redirect_to room_status_path(room)
          else
            turbo_nav_or_redirect_to waiting_for_new_game_path(room)
          end
        end
      end
    end
  end

  def check_navigation
    room = Room.find(params[:id])
    canonical = current = version = nil

    # Read the room, its prompt and the player's status from one snapshot so
    # the reply names a single committed phase. The client drops replies whose
    # phase_version is older than one it has already been sent to.
    Room.transaction do
      room.reload
      @current_user.reload
      version = room.phase_version
      canonical = path_for_current_phase(room, @current_user)
      current = current_phase_path?(room, canonical)
    end
    render json: { redirect_to: current ? nil : canonical, phase_version: version }
  end

  private

  def current_phase_path?(room, canonical)
    current_path = params[:current_path]

    # On a submitted screen the player's status can lag behind the saved
    # answer/vote. Reconcile the room phase instead, including the transition
    # from Counting Votes to Round Complete which keeps the same URL.
    if params[:submitted_phase].present?
      prompt = room.current_game&.current_game_prompt
      return prompt.present? && room.status == params[:submitted_phase] &&
        [ game_prompt_waiting_path(prompt), game_prompt_results_path(prompt) ].include?(current_path)
    end

    # Both lobby screens stay put until a game starts.
    if room.status.in?(LOBBY_PHASES) && current_path.in?([ show_room_path, waiting_for_new_game_path(room) ])
      return true
    end

    current_path == canonical
  end

  def require_endgame_phase
    room = Room.find(params[:id])
    return if room.current_game.present? &&
              room.status.in?([ RoomStatus::FinalResults, RoomStatus::Credits ])
    turbo_nav_or_redirect_to show_room_path
  end

  def can_view_status?(room)
    return false unless @current_user&.room_id == room.id
    @current_user.creator? || (discord_authenticated? && @current_user.navigator?)
  end

  def can_control_room?(room)
    return false unless @current_user&.room_id == room.id
    @current_user.creator? || (discord_authenticated? && @current_user.navigator?)
  end

  def in_room?
    # Check if the user is in the room if a room specific page is being accessed.
    if params[:id] && @current_user&.room_id != params[:id].to_i
      flash[:notice] = "Navigating you to the right room..."
      if discord_authenticated?
        turbo_nav_or_redirect_to show_room_path
      else
        redirect_to controller: "rooms", id: @current_user&.room_id, action: "status"
      end
    end
  end

  # Database half of entering a prompt's Answering phase. Call inside a
  # transition so a failure leaves the previous phase intact; broadcast with
  # broadcast_game_prompt_started once the transition has committed.
  def advance_to_game_prompt!(room, next_game_prompt_id)
    User.players.where(room: room).update_all(status: UserStatus::Answering)
    room.update!(status: RoomStatus::Answering)
    next_game_phase_time = Time.now + room.time_to_answer_seconds + GameConstants::COUNTDOWN_FORGIVENESS_SECONDS

    # Start timer for answers
    job = AnsweringTimesUpJob.set(wait_until: next_game_phase_time).perform_later(room, next_game_prompt_id, room.current_game_id)
    room.current_game.update!(
      current_game_prompt_id: next_game_prompt_id,
      next_game_phase_time: next_game_phase_time,
      answering_timer_job_id: job.job_id
    )
  end

  def broadcast_game_prompt_started(room, game_prompt_id)
    GamePhasesService.new(room).broadcast_avatar_accolades

    room.broadcast_phase_navigation("/game_prompts/#{game_prompt_id}", version: @committed_phase_version)
  end

  # Applies the block's writes under the room row lock, but only when the
  # freshly reloaded room is in one of the `from` phases (and, with
  # require_game, still has a current game). Any exception rolls back every
  # write so the previous phase stays intact. Returns true once applied and
  # records the phase version it wrote for the navigation broadcast.
  def transition_room(room, from:, require_game: false)
    applied = false
    room.with_lock do
      next unless room.status.in?(Array(from))
      next if require_game && room.current_game.nil?

      yield
      @committed_phase_version = room.phase_version
      applied = true
    end
    applied
  end

  # Response for a transition the room's current phase does not allow, such
  # as a repeated click or a stale page. Nothing was changed, so send the
  # requester to wherever the room actually is.
  def reject_transition(room)
    room.reload
    flash[:alert] = "That action is no longer available."
    path = if @current_user&.creator?
      room_status_path(room)
    else
      path_for_current_phase(room, @current_user)
    end
    turbo_nav_or_redirect_to path
  end

  def current_user
    @current_user ||= User.find_by_id(session[:user_id])
  end

  def room_params
    params.expect(room: [ :code ])
  end

  def create_game_prompts(story, game)
    blanks = Blank.where(story_id: story.id)
    selected_prompts = []
    game_prompts = blanks.map.with_index do |blank, order|
      # Select a random unchosen prompt associated with this story
      available = StoryPrompt.where(blank: blank).where.not(id: selected_prompts)
      if available.empty?
        raise TransitionFailed, "No prompts available for blank #{blank.id} (tags: #{blank.tags}) in story #{story.id}"
      end
      story_prompt = available.sample
      selected_prompts << story_prompt.prompt_id
      GamePrompt.create!(
        game: game,
        prompt: story_prompt.prompt,
        blank: blank,
        order: order
      )
    end
    game_prompts
  end

  def settings_params
    params.require(:room).permit(:time_to_answer_seconds, :time_to_vote_seconds, :voting_style, :smooth_answers)
  end

  # Redirects player to the appropriate game page based on room status.
  def redirect_to_active_game
    return unless @current_room.current_game&.current_game_prompt

    prompt_id = @current_room.current_game.current_game_prompt.id

    case @current_room.status
    when RoomStatus::Answering
      if @current_user.audience?
        turbo_nav_or_redirect_to game_prompt_waiting_path(prompt_id)
      else
        turbo_nav_or_redirect_to game_prompt_path(prompt_id)
      end
    when RoomStatus::Voting
      turbo_nav_or_redirect_to game_prompt_voting_path(prompt_id)
    when RoomStatus::Results
      turbo_nav_or_redirect_to game_prompt_results_path(prompt_id)
    when RoomStatus::FinalResults
      turbo_nav_or_redirect_to room_story_path(@current_room)
    when RoomStatus::Credits
      turbo_nav_or_redirect_to room_game_credits_path(@current_room)
    end
  end
end
