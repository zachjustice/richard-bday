require "test_helper"
require "timeout"

# Uses separate HTTP sessions and database connections so the two requests
# can reach the same Results transition before either acquires the room lock.
class ConcurrentRoomAdvanceTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    suffix = SecureRandom.hex(4)
    @room = Room.create!(code: "ca#{suffix}", status: RoomStatus::WaitingRoom,
      is_discord_activity: true, discord_instance_id: "inst-#{suffix}", discord_channel_id: "ch-#{suffix}")
    @creator = User.create!(name: "Creator-ca#{suffix}", room: @room, role: User::CREATOR)
    @navigator = User.create!(name: "Nav-ca#{suffix}", room: @room, role: User::NAVIGATOR,
      discord_id: "nav-#{suffix}", discord_username: "nav#{suffix}")
    @headers = { "Authorization" => "Bearer #{DiscordActivityToken.create_for_user(@navigator).token}" }

    resume_session_as(@room.code, @creator.name)
    post initialize_room_path(@room)
    post start_room_path(@room), params: { story: stories(:one).id }
    assert_equal RoomStatus::Answering, @room.reload.status
    @room.update!(status: RoomStatus::Results)
  end

  test "overlapping authenticated advances use one next round and one deadline" do
    first_prompt_id = @room.current_game.current_game_prompt_id
    clear_enqueued_jobs
    arrivals = 0
    connections = []
    mutex = Mutex.new
    condition = ConditionVariable.new
    gate = lambda do |connection_id|
      mutex.synchronize do
        connections << connection_id
        arrivals += 1
        condition.broadcast if arrivals == 2
        Timeout.timeout(10) { condition.wait(mutex) until arrivals == 2 }
      end
    end

    original_transition = RoomsController.instance_method(:transition_room)
    RoomsController.define_method(:transition_room) do |*args, **kwargs, &block|
      gate.call(ActiveRecord::Base.connection.object_id) if kwargs[:from] == RoomStatus::Results
      original_transition.bind_call(self, *args, **kwargs, &block)
    end
    RoomsController.send(:private, :transition_room)

    begin
      requests = 2.times.map do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            session = ActionDispatch::Integration::Session.new(Rails.application)
            session.post(next_room_path(@room), params: { game_prompt_id: first_prompt_id },
              headers: @headers, as: :turbo_stream)
            session.response.status
          end
        end
      end
      statuses = requests.map(&:value)
    ensure
      RoomsController.define_method(:transition_room, original_transition)
      RoomsController.send(:private, :transition_room)
    end

    assert_equal 2, connections.uniq.size
    assert_equal [ 200, 200 ], statuses.sort
    game = @room.reload.current_game
    assert_equal RoomStatus::Answering, @room.status
    assert_equal 1, game.current_game_prompt.order
    assert game.next_game_phase_time
    assert game.answering_timer_job_id
    jobs = enqueued_jobs.select do |job|
      job[:job] == AnsweringTimesUpJob && job[:args].first["_aj_globalid"] == @room.to_global_id.to_s
    end
    assert_equal 1, jobs.size
  end
end
