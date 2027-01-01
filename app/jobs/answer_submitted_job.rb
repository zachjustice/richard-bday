class AnswerSubmittedJob < ApplicationJob
  # `revision` is the answer revision this job was enqueued for. A newer
  # submission or a "Change Answer" reopen bumps the revision, so a delayed
  # job for an older revision cannot mark the player as answered.
  def perform(answer, revision = nil)
    room = answer.game.room

    accepted = false
    should_start_voting = false
    users_in_room = answered_users = nil

    room.with_lock do
      # nil: enqueued before answers had revisions.
      current_revision = Answer.where(id: answer.id).pick(:revision)
      next if current_revision.nil?
      next unless revision.nil? || current_revision == revision
      next unless room.accepting_answers_for?(answer.game_id, answer.game_prompt_id)

      answer.user.update!(status: UserStatus::Answered)
      answered_users, users_in_room = room.answer_progress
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
