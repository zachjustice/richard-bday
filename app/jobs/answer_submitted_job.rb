class AnswerSubmittedJob < ApplicationJob
  def perform(answer)
    room = answer.game.room

    accepted = false
    should_start_voting = false
    users_in_room = answered_users = nil

    room.with_lock do
      game = room.current_game
      next unless room.status == RoomStatus::Answering &&
        room.current_game_id == answer.game_id &&
        game&.current_game_prompt_id == answer.game_prompt_id

      answer.user.update!(status: UserStatus::Answered)
      users_in_room = User.players.where(room: room).count
      answered_users = User.players.where(room: room, status: UserStatus::Answered).count
      should_start_voting = answered_users >= users_in_room
      accepted = true
    end
    return unless accepted

    Turbo::StreamsChannel.broadcast_replace_to(
      "rooms:#{room.id}:answers",
      target: "user_list_user_#{answer.user.id}",
      partial: "rooms/partials/user_with_status_item",
      locals: { user: answer.user, completed: true, color: "blue", animate_move: true }
    )

    # Update roaming avatar status badge
    Turbo::StreamsChannel.broadcast_replace_to(
      "rooms:#{room.id}:avatar-status",
      target: "waiting_room_user_#{answer.user.id}",
      partial: "rooms/partials/user_list_item",
      locals: { user: answer.user }
    )

    # Update "X of N done" counter
    Turbo::StreamsChannel.broadcast_action_to(
      "rooms:#{room.id}:avatar-status",
      action: :update,
      target: "players-done-count",
      html: "#{answered_users} of #{users_in_room}"
    )

    # Check if its time to start voting!
    if should_start_voting
      GamePhasesService.new(room).move_to_voting(expected_game_id: answer.game_id, expected_game_prompt_id: answer.game_prompt_id)
    end
  end
end
