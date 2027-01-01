class VoteSubmittedJob < ApplicationJob
  def perform(vote)
    room = vote.game.room

    # Audience votes are cosmetic - skip status updates and auto-advance
    return if vote.audience?

    user = vote.user

    accepted = false
    should_show_results = false
    users_in_room = voted_users = nil

    room.with_lock do
      game = room.current_game
      next unless room.status == RoomStatus::Voting &&
        room.current_game_id == vote.game_id &&
        game&.current_game_prompt_id == vote.game_prompt_id

      # Ranked votes only complete the player's turn once every rank is saved.
      if room.ranked_voting?
        answers_count = Answer.where(game_prompt_id: vote.game_prompt_id)
          .where.not(user_id: user.id).count
        required_ranks = [ answers_count, room.max_ranks ].min
        submitted_ranks = Vote.where(user_id: user.id, game_prompt_id: vote.game_prompt_id).count
        next if submitted_ranks < required_ranks
      end

      user.update!(status: UserStatus::Voted)
      users_in_room = User.players.where(room_id: room.id).count
      voted_users = User.players.where(room_id: room.id, status: UserStatus::Voted).count
      should_show_results = voted_users >= users_in_room
      accepted = true
    end
    return unless accepted

    Turbo::StreamsChannel.broadcast_replace_to(
      "rooms:#{room.id}:votes",
      target: "user_list_user_#{user.id}",
      partial: "rooms/partials/user_with_status_item",
      locals: { user: user, completed: true, color: "indigo", animate_move: true }
    )

    # Update roaming avatar status badge
    Turbo::StreamsChannel.broadcast_replace_to(
      "rooms:#{room.id}:avatar-status",
      target: "waiting_room_user_#{user.id}",
      partial: "rooms/partials/user_list_item",
      locals: { user: user }
    )

    # Update "X of N done" counter
    Turbo::StreamsChannel.broadcast_action_to(
      "rooms:#{room.id}:avatar-status",
      action: :update,
      target: "players-done-count",
      html: "#{voted_users} of #{users_in_room}"
    )

    # Check if its time to view the results!
    if should_show_results
      GamePhasesService.new(room).move_to_results(expected_game_id: vote.game_id, expected_game_prompt_id: vote.game_prompt_id)
    end
  end
end
