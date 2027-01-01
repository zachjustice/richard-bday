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
    all_ballots_final = false
    old_timer_job_id = nil
    @room.with_lock do
      game = @room.current_game
      next unless @room.status == RoomStatus::Answering &&
        @room.current_game_id == expected_game_id &&
        game&.current_game_prompt_id == expected_game_prompt_id
      if require_quorum
        answered, total = @room.answer_progress
        next unless answered >= total
      end

      players = User.players.where(room: @room)
      players.update_all(status: UserStatus::Voting)

      # Players with no one else's answer to choose have an empty, complete
      # ballot. Finalize them now so they cannot hold up the round.
      answer_user_ids = Answer.where(game_id: expected_game_id, game_prompt_id: expected_game_prompt_id).pluck(:user_id)
      no_choice_ids = players.pluck(:id).select { |id| (answer_user_ids - [ id ]).empty? }
      players.where(id: no_choice_ids).update_all(status: UserStatus::Voted) if no_choice_ids.any?
      voted, total = @room.vote_progress
      all_ballots_final = total.positive? && voted >= total

      old_timer_job_id = game.answering_timer_job_id

      # Schedule deadline for voting
      next_game_phase_time = Time.now + @room.time_to_vote_seconds + GameConstants::COUNTDOWN_FORGIVENESS_SECONDS
      job = VotingTimesUpJob.set(wait_until: next_game_phase_time).perform_later(@room, expected_game_prompt_id, expected_game_id)
      game.update!(next_game_phase_time: next_game_phase_time, voting_timer_job_id: job.job_id)
      @room.update!(status: RoomStatus::Voting)
      moved = true
    end
    return false unless moved

    cancel_scheduled_job(old_timer_job_id)
    broadcast_avatar_accolades

    status_data = RoomStatusService.new(@room).call
    update_room_status_view("rooms/status/voting", status_data)

    Turbo::StreamsChannel.broadcast_action_to(
      "rooms:#{@room.id}:nav-updates",
      action: :navigate,
      target: "/game_prompts/#{@room.current_game.current_game_prompt.id}/voting",
    )

    move_to_results(expected_game_id: expected_game_id, expected_game_prompt_id: expected_game_prompt_id) if all_ballots_final
    true
  end

  # Marks a player's ballot for the current prompt as final, once. A ballot is
  # final when it holds every required choice, or needs none because no other
  # player answered. Returns false, changing nothing, when voting for that
  # prompt is closed, the ballot is incomplete, or it was already finalized.
  # Moves to Results when this was the last outstanding ballot.
  def finalize_player_ballot(user, expected_game_id:, expected_game_prompt_id:)
    finalized = false
    voted = total = nil

    @room.with_lock do
      next unless @room.accepting_votes_for?(expected_game_id, expected_game_prompt_id)

      user.reload
      next if user.status == UserStatus::Voted
      next unless user.player? && user.is_active

      eligible = Answer.where(game_id: expected_game_id, game_prompt_id: expected_game_prompt_id)
        .where.not(user_id: user.id).count
      submitted = Vote.by_players.where(user_id: user.id, game_prompt_id: expected_game_prompt_id).count
      next if submitted < @room.required_ballot_size(eligible)

      user.update!(status: UserStatus::Voted)
      voted, total = @room.vote_progress
      finalized = true
    end
    return false unless finalized

    Turbo::StreamsChannel.broadcast_replace_to(
      "rooms:#{@room.id}:votes",
      target: "user_list_user_#{user.id}",
      partial: "rooms/partials/user_with_status_item",
      locals: { user: user, completed: true, color: "indigo", animate_move: true }
    )

    # Update roaming avatar status badge
    Turbo::StreamsChannel.broadcast_replace_to(
      "rooms:#{@room.id}:avatar-status",
      target: "waiting_room_user_#{user.id}",
      partial: "rooms/partials/user_list_item",
      locals: { user: user }
    )

    # Update "X of N done" counter
    Turbo::StreamsChannel.broadcast_action_to(
      "rooms:#{@room.id}:avatar-status",
      action: :update,
      target: "players-done-count",
      html: "#{voted} of #{total}"
    )

    if voted >= total
      move_to_results(expected_game_id: expected_game_id, expected_game_prompt_id: expected_game_prompt_id)
    end
    true
  end

  # Voting -> Results. Returns false, changing nothing, when the room has
  # already left Voting or has moved to another game or prompt.
  def move_to_results(expected_game_id:, expected_game_prompt_id:)
    moved = false
    old_timer_job_id = nil
    @room.with_lock do
      game = @room.current_game
      next unless @room.status == RoomStatus::Voting &&
        @room.current_game_id == expected_game_id &&
        game&.current_game_prompt_id == expected_game_prompt_id

      old_timer_job_id = game.voting_timer_job_id
      SelectWinnerService.new(game.current_game_prompt, @room).call
      @room.update!(status: RoomStatus::Results)
      moved = true
    end
    return false unless moved

    cancel_scheduled_job(old_timer_job_id)
    broadcast_avatar_accolades

    status_data = RoomStatusService.new(@room).call
    update_room_status_view("rooms/status/results", status_data)

    Turbo::StreamsChannel.broadcast_action_to(
      "rooms:#{@room.id}:nav-updates",
      action: :navigate,
      target: "/game_prompts/#{@room.current_game.current_game_prompt.id}/results",
    )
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
