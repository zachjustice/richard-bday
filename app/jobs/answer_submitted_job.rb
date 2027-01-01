class AnswerSubmittedJob < ApplicationJob
  # `revision` is the answer revision this job was enqueued for. A newer
  # submission or a "Change Answer" reopen bumps the revision, so a delayed
  # job for an older revision cannot mark the player as answered.
  def perform(answer, revision = nil)
    room = answer.game.room

    accepted = false
    should_start_voting = false
    accepted_revision = nil

    room.with_lock do
      # Jobs enqueued before revisions existed are valid only at revision zero.
      current_revision = Answer.where(id: answer.id).pick(:revision)
      next if current_revision.nil?
      next unless revision.nil? ? current_revision.zero? : current_revision == revision
      next unless room.accepting_answers_for?(answer.game_id, answer.game_prompt_id)

      answer.user.update!(status: UserStatus::Answered)
      answered_users, users_in_room = room.answer_progress
      should_start_voting = answered_users >= users_in_room
      accepted_revision = current_revision
      accepted = true
    end
    return unless accepted

    # The write above has committed. Serialize the event with reopens and
    # resubmissions, and discard it if the revision or phase changed.
    room.with_lock do
      next unless room.accepting_answers_for?(answer.game_id, answer.game_prompt_id)
      next unless Answer.where(id: answer.id).pick(:revision) == accepted_revision

      user = User.find(answer.user_id)
      next unless user.status == UserStatus::Answered

      answered_users, users_in_room = room.answer_progress
      Turbo::StreamsChannel.broadcast_replace_to(
        "rooms:#{room.id}:answers",
        target: "user_list_user_#{user.id}",
        partial: "rooms/partials/user_with_status_item",
        locals: { user: user, completed: true, color: "blue", animate_move: true }
      )

      Turbo::StreamsChannel.broadcast_replace_to(
        "rooms:#{room.id}:avatar-status",
        target: "waiting_room_user_#{user.id}",
        partial: "rooms/partials/user_list_item",
        locals: { user: user }
      )

      Turbo::StreamsChannel.broadcast_action_to(
        "rooms:#{room.id}:avatar-status",
        action: :update,
        target: "players-done-count",
        html: "#{answered_users} of #{users_in_room}"
      )
    end

    # Check if its time to start voting!
    if should_start_voting
      GamePhasesService.new(room).move_to_voting(expected_game_id: answer.game_id, expected_game_prompt_id: answer.game_prompt_id, require_quorum: true)
    end
  end
end
