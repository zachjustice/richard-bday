require "test_helper"
require "timeout"

# The final submission and the phase timer each run on their own database
# connection and are held at the transition's entry until both have passed
# their own stale checks. Only the room lock then decides which one wins.
class ConcurrentPhaseCompletionTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  self.use_transactional_tests = false

  setup do
    suffix = SecureRandom.hex(4)
    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_action_to) { |*| }

    @room = Room.create!(code: "cp#{suffix}", status: RoomStatus::Answering, voting_style: "vote_once")
    story = Story.create!(title: "CP #{suffix}", text: "test", original_text: "test", published: true)
    editor = Editor.create!(username: "cp#{suffix}", email: "cp#{suffix}@test.com",
      password: "password123", password_confirmation: "password123")
    prompt = Prompt.create!(description: "CP prompt #{suffix}", tags: "noun", creator: editor)
    @game = Game.create!(story: story, room: @room)
    @game_prompt = GamePrompt.create!(game: @game, prompt: prompt, blank: Blank.create!(story: story, tags: "noun"), order: 0)
    @room.update!(current_game: @game)
    @game.update!(current_game_prompt: @game_prompt, answering_timer_job_id: "answering-timer")
    User.create!(name: "Creator-cp#{suffix}", room: @room, role: User::CREATOR)
    @alice = User.create!(name: "Alice-cp#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Answered)
    @bob = User.create!(name: "Bob-cp#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Answering)
    @alice_answer = Answer.create!(game: @game, game_prompt: @game_prompt, user: @alice, text: "alpha")
    @bob_answer = Answer.create!(game: @game, game_prompt: @game_prompt, user: @bob, text: "bravo")
    clear_enqueued_jobs
  end

  test "final answer and answering timeout move to voting once" do
    results = race(:move_to_voting,
      -> { AnswerSubmittedJob.perform_now(Answer.find(@bob_answer.id)) },
      -> { AnsweringTimesUpJob.perform_now(Room.find(@room.id), @game_prompt.id, @game.id) })

    assert_equal [ false, true ], results.sort_by { |r| r ? 1 : 0 }
    assert_equal RoomStatus::Voting, @room.reload.status
    assert_equal [ UserStatus::Voting ], User.players.where(room: @room).distinct.pluck(:status)
    voting_jobs = enqueued_jobs.select { |job| job[:job] == VotingTimesUpJob && job[:args].second == @game_prompt.id }
    assert_equal 1, voting_jobs.size
    assert_equal voting_jobs.first.fetch("job_id"), @game.reload.voting_timer_job_id
  end

  test "final vote and voting timeout move to results with one winner" do
    @room.update!(status: RoomStatus::Voting)
    User.players.where(room: @room).update_all(status: UserStatus::Voting)
    @alice.update!(status: UserStatus::Voted)
    @game.update!(voting_timer_job_id: "voting-timer")
    # A tie, so each path would pick its own random winner if both ran.
    Vote.insert_all!([
      vote_row(@alice, @bob_answer),
      vote_row(@bob, @alice_answer)
    ])
    bob_vote = Vote.find_by!(user: @bob, game_prompt: @game_prompt)

    results = race(:move_to_results,
      -> { VoteSubmittedJob.perform_now(bob_vote) },
      -> { VotingTimesUpJob.perform_now(Room.find(@room.id), @game_prompt.id, @game.id) })

    assert_equal [ false, true ], results.sort_by { |r| r ? 1 : 0 }
    assert_equal RoomStatus::Results, @room.reload.status
    assert_equal 1, Answer.where(game_prompt: @game_prompt, won: true).count
    assert_equal 2, Answer.where(game_prompt: @game_prompt).count
  end

  private

  def vote_row(user, answer)
    now = Time.current
    { user_id: user.id, answer_id: answer.id, game_id: @game.id, game_prompt_id: @game_prompt.id,
      rank: nil, vote_type: "player", created_at: now, updated_at: now }
  end

  # Runs both paths in threads, holding each at the start of `transition`
  # until the other arrives. Returns the transition's return values.
  def race(transition, *paths)
    mutex = Mutex.new
    condition = ConditionVariable.new
    arrivals = 0
    results = []
    connections = []
    original = GamePhasesService.instance_method(transition)
    GamePhasesService.define_method(transition) do |**kwargs|
      mutex.synchronize do
        connections << ActiveRecord::Base.connection.object_id
        arrivals += 1
        condition.broadcast if arrivals == paths.size
        Timeout.timeout(10) { condition.wait(mutex) until arrivals == paths.size }
      end
      original.bind_call(self, **kwargs).tap { |moved| mutex.synchronize { results << moved } }
    end

    begin
      paths.map do |path|
        Thread.new { ActiveRecord::Base.connection_pool.with_connection { path.call } }
      end.each(&:join)
    ensure
      GamePhasesService.define_method(transition, original)
    end

    assert_equal paths.size, connections.uniq.size, "each path must use its own connection"
    results
  end
end
