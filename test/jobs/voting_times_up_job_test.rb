require "test_helper"

class VotingTimesUpJobTest < ActionDispatch::IntegrationTest
  def setup
    suffix = SecureRandom.hex(4)

    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_action_to) { |*| }

    @room = Room.create!(code: "vt#{suffix}", status: RoomStatus::Voting)
    @story = Story.create!(title: "VTU #{suffix}", text: "test", original_text: "test", published: true)
    @game = Game.create!(story: @story, room: @room)
    @blank = Blank.create!(story: @story, tags: "noun")
    @editor = Editor.create!(username: "vt#{suffix}", email: "vt#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @prompt = Prompt.create!(description: "VTU prompt #{suffix}", tags: "noun", creator: @editor)
    @game_prompt = GamePrompt.create!(game: @game, prompt: @prompt, blank: @blank, order: 0)
    @room.update!(current_game: @game)
    @game.update!(current_game_prompt: @game_prompt)

    @creator = User.create!(name: "Creator-vt#{suffix}", room: @room, role: User::CREATOR)
  end

  test "calls move_to_results when status is Voting and game_prompt_id matches" do
    move_called = false
    GamePhasesService.stub_any_instance(:move_to_results, proc { move_called = true }) do
      VotingTimesUpJob.perform_now(@room, @game_prompt.id)
    end
    assert move_called
  end

  test "does nothing when room status is not Voting" do
    @room.update!(status: RoomStatus::Answering)

    move_called = false
    GamePhasesService.stub_any_instance(:move_to_results, proc { move_called = true }) do
      VotingTimesUpJob.perform_now(@room, @game_prompt.id)
    end
    assert_not move_called
  end

  test "does nothing when game_prompt_id does not match current" do
    move_called = false
    GamePhasesService.stub_any_instance(:move_to_results, proc { move_called = true }) do
      VotingTimesUpJob.perform_now(@room, @game_prompt.id + 999)
    end
    assert_not move_called
  end

  test "deadline ignores a persisted partial ranked ballot" do
    player1, player2, _player3, _answer1, answer2, answer3 = ranked_ballot_players_and_answers
    save_player_vote(player1, answer2, rank: 1)
    save_player_vote(player1, answer3, rank: 2)
    save_player_vote(player2, answer3, rank: 1)

    assert_not @room.player_ballot_complete?(user_id: player2.id, game_id: @game.id, game_prompt_id: @game_prompt.id)
    assert_not GamePhasesService.new(@room).finalize_player_ballot(
      player2, expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id
    )

    VotingTimesUpJob.perform_now(@room, @game_prompt.id, @game.id)

    assert_equal RoomStatus::Results, @room.reload.status
    assert answer2.reload.won?, "the partial ballot must contribute no points"
    assert_not answer3.reload.won?

    results = RoomStatusService.new(@room).call
    assert_equal 30, results[:points_by_answer][answer2.id]
    assert_equal 20, results[:points_by_answer][answer3.id]
    assert_equal 1, results[:votes_by_answer][answer2.id].size
    assert_equal 1, results[:votes_by_answer][answer3.id].size

    podium = CreditsService.new(@game).call[:podium]
    assert_equal [ [ answer2.user_id, 30 ], [ answer3.user_id, 20 ] ],
      podium.map { |entry| [ entry[:user].id, entry[:points] ] }

    get "/game_prompts/#{@game_prompt.id}/tooltip"
    assert_response :success
    rows = response.parsed_body.css(".tooltip-content .flex.flex-col > div")
    assert_includes rows.find { |row| row.text.include?(answer2.text) }.text, "1 vote"
    assert_includes rows.find { |row| row.text.include?(answer3.text) }.text, "1 vote"
  end

  test "deadline ignores a persisted self vote in a ranked ballot" do
    player1, player2, _player3, answer1, answer2, answer3 = ranked_ballot_players_and_answers
    save_player_vote(player1, answer3, rank: 1)
    save_player_vote(player1, answer2, rank: 2)
    save_player_vote(player2, answer2, rank: 1)
    save_player_vote(player2, answer1, rank: 2)

    assert_not @room.player_ballot_complete?(user_id: player2.id, game_id: @game.id, game_prompt_id: @game_prompt.id)
    assert_not GamePhasesService.new(@room).finalize_player_ballot(
      player2, expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id
    )

    VotingTimesUpJob.perform_now(@room, @game_prompt.id, @game.id)

    assert_equal RoomStatus::Results, @room.reload.status
    assert answer3.reload.won?, "the self vote must contribute no points"
    assert_not answer2.reload.won?
  end

  test "selects the winner as part of the Results transition" do
    VotingTimesUpJob.perform_now(@room, @game_prompt.id, @game.id)

    assert_equal RoomStatus::Results, @room.reload.status
    assert Answer.where(game_prompt: @game_prompt, won: true).exists?
  end

  private

  def ranked_ballot_players_and_answers
    @room.update!(voting_style: "ranked_top_3")
    @game.update!(voting_style: "ranked_top_3")
    players = 3.times.map do |index|
      User.create!(name: "Voter#{index}-#{SecureRandom.hex(4)}", room: @room, role: User::PLAYER, status: UserStatus::Voting)
    end
    answers = players.each_with_index.map do |player, index|
      Answer.create!(game: @game, game_prompt: @game_prompt, user: player, text: "Answer #{index}")
    end
    players + answers
  end

  def save_player_vote(player, answer, rank:)
    Vote.create!(user: player, answer: answer, game: @game, game_prompt: @game_prompt, vote_type: "player", rank: rank)
  end
end
