require "test_helper"
require "timeout"

class ConcurrentPlayerVoteTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    @room = rooms(:one)
    @game = games(:one)
    @game_prompt = game_prompts(:one)
    @answer = answers(:one)
    @user = users(:one)
    @room.update!(status: RoomStatus::Voting, current_game: @game)
    @game.update!(current_game_prompt: @game_prompt)
    Vote.where(game_prompt: @game_prompt).delete_all

    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_action_to) { |*| }
  end

  test "player request arriving during Results transition cannot write a late vote" do
    entered = Queue.new
    release_vote = Queue.new
    original = VotesController.instance_method(:create_single_vote)
    VotesController.define_method(:create_single_vote) do
      entered << true
      release_vote.pop
      original.bind_call(self)
    end
    VotesController.send(:private, :create_single_vote)

    vote_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        session = ActionDispatch::Integration::Session.new(Rails.application)
        session.post("/session/resume", params: { code: @room.code, name: @user.name })
        session.post("/vote", params: { answer_id: @answer.id, game_prompt_id: @game_prompt.id })
        session.response.status
      end
    end

    begin
      Timeout.timeout(10) { entered.pop }
      assert GamePhasesService.new(Room.find(@room.id)).move_to_results(
        expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id
      )
    ensure
      release_vote << true
      VotesController.define_method(:create_single_vote, original)
      VotesController.send(:private, :create_single_vote)
    end

    assert_equal 302, Timeout.timeout(10) { vote_thread.value }
    assert_equal RoomStatus::Results, @room.reload.status
    assert_equal 0, Vote.where(game_prompt: @game_prompt, vote_type: "player").count
    assert_equal @answer.id, Answer.find_by!(game_prompt: @game_prompt, won: true).id
  end
end
