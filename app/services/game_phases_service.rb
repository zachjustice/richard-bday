class GamePhasesService
  def initialize(room)
    if room.is_a?(Integer)
      @room = Room.find(room)
    elsif room.is_a?(Room)
      @room = room
    else
      raise "Invalid parameter. 'room': #{room}."
    end
  end

  # Answering -> Voting. Returns false, changing nothing, when the room has
  # already left Answering or has moved to another game or prompt. Answer
  # jobs require quorum; the deadline job may advance an incomplete round.
  def move_to_voting(expected_game_id:, expected_game_prompt_id:, require_quorum: false)
    moved = false
    old_timer_job_id = nil
    committed_version = nil
    @room.with_lock do
      game = @room.current_game
      next unless @room.status == RoomStatus::Answering &&
        @room.current_game_id == expected_game_id &&
        game&.current_game_prompt_id == expected_game_prompt_id
      if require_quorum
        answered, total = @room.answer_progress
        next unless answered >= total
      end

      User.players.where(room: @room).update_all(status: UserStatus::Voting)

      old_timer_job_id = game.answering_timer_job_id

      # Schedule deadline for voting
      next_game_phase_time = Time.now + @room.time_to_vote_seconds + GameConstants::COUNTDOWN_FORGIVENESS_SECONDS
      job = VotingTimesUpJob.set(wait_until: next_game_phase_time).perform_later(@room, expected_game_prompt_id, expected_game_id)
      game.update!(next_game_phase_time: next_game_phase_time, voting_timer_job_id: job.job_id)
      @room.update!(status: RoomStatus::Voting)
      committed_version = @room.phase_version
      moved = true
    end
    return false unless moved

    cancel_scheduled_job(old_timer_job_id)
    broadcast_avatar_accolades

    status_data = RoomStatusService.new(@room).call
    update_room_status_view("rooms/status/voting", status_data)

    # Name the phase this call committed, not whatever the room holds now.
    @room.broadcast_phase_navigation("/game_prompts/#{expected_game_prompt_id}/voting", version: committed_version)
    true
  end

  # Voting -> Results. Returns false, changing nothing, when the room has
  # already left Voting or has moved to another game or prompt.
  def move_to_results(expected_game_id:, expected_game_prompt_id:)
    moved = false
    old_timer_job_id = nil
    committed_version = nil
    @room.with_lock do
      game = @room.current_game
      next unless @room.status == RoomStatus::Voting &&
        @room.current_game_id == expected_game_id &&
        game&.current_game_prompt_id == expected_game_prompt_id

      old_timer_job_id = game.voting_timer_job_id
      SelectWinnerService.new(game.current_game_prompt, @room).call
      @room.update!(status: RoomStatus::Results)
      committed_version = @room.phase_version
      moved = true
    end
    return false unless moved

    cancel_scheduled_job(old_timer_job_id)
    broadcast_avatar_accolades

    status_data = RoomStatusService.new(@room).call
    update_room_status_view("rooms/status/results", status_data)

    @room.broadcast_phase_navigation("/game_prompts/#{expected_game_prompt_id}/results", version: committed_version)
    true
  end

  # Broadcast Turbo Stream to update the status page with the given partial and status_data
  def update_room_status_view(partial, status_data, remove_sidebar = false)
    Turbo::StreamsChannel.broadcast_action_to(
      "rooms:#{@room.id}:status",
      action: :update,
      target: "turbo-target-status-page",
      partial: partial,
      locals: status_data
    )

    if remove_sidebar
      Turbo::StreamsChannel.broadcast_action_to(
        "rooms:#{@room.id}:status",
        action: :update,
        target: "turbo-target-sidebar",
        html: ""
      )
    else
      Turbo::StreamsChannel.broadcast_action_to(
        "rooms:#{@room.id}:status",
        action: :update,
        target: "turbo-target-sidebar",
        partial: "rooms/status/sidebar",
        locals: status_data
      )
    end
  end

  # Rebroadcast every player's user_list_item partial. The partial reads
  # current accolades from Game#accolade_for, so this single method works
  # for round transitions, the Credits phase, and the game_credits safety net.
  def broadcast_avatar_accolades
    User.players.where(room: @room).find_each do |user|
      Turbo::StreamsChannel.broadcast_replace_to(
        "rooms:#{@room.id}:avatar-status",
        target: "waiting_room_user_#{user.id}",
        partial: "rooms/partials/user_list_item",
        locals: { user: user }
      )
    end
  end

  private

  def cancel_scheduled_job(job_id)
    return if job_id.blank?
    return unless defined?(SolidQueue::ScheduledExecution)

    SolidQueue::ScheduledExecution.joins(:job)
      .where(solid_queue_jobs: { active_job_id: job_id })
      .delete_all
  rescue ActiveRecord::StatementInvalid
    # SolidQueue tables may not exist in test environment
  end
end
