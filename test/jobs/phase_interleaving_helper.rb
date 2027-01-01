require "minitest/mock"

# A phase transition scheduled at the player's status write must wait for the
# room lock. Running the schedule at this exact boundary makes the race
# repeatable without relying on thread timing or SQLite's lock behavior.
module PhaseInterleavingHelper
  def assert_transition_waits_for_status_write(record:, job:, transition_status:, user_status:, next_prompt: nil)
    room = record.game.room
    user = record.user
    lock_held = false
    transition_pending = false
    transition = lambda do
      room.update!(status: transition_status)
      room.current_game.update!(current_game_prompt: next_prompt) if next_prompt
      user.update_columns(status: user_status)
    end

    original_lock = Room.instance_method(:with_lock)
    original_update = User.instance_method(:update!)
    room.stub(:with_lock, lambda { |*args, &block|
      lock_held = true
      begin
        original_lock.bind_call(room, *args, &block)
      ensure
        lock_held = false
      end
    }) do
      user.stub(:update!, lambda { |attributes|
        if lock_held
          transition_pending = true
        else
          transition.call
        end
        original_update.bind_call(user, attributes)
      }) do
        job.perform_now(record)
      end
    end

    transition.call if transition_pending
    assert_equal transition_status, room.reload.status
    assert_equal user_status, user.reload.status
    assert_equal next_prompt.id, room.current_game.reload.current_game_prompt_id if next_prompt
  end
end
