require "test_helper"
require "timeout"

class VotesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @room = rooms(:one)
    @user = users(:one)
    @game = games(:one)
    @game_prompt = game_prompts(:one)

    @room.update!(current_game_id: @game.id, status: RoomStatus::Voting)
    @game.update!(current_game_prompt_id: @game_prompt.id, next_game_phase_time: 30.seconds.from_now)
    @user.update!(room_id: @room.id, status: UserStatus::Voting)
    @player2 = User.create!(name: "VoterTwo", room: @room, role: User::PLAYER, status: UserStatus::Voting)
    @player3 = User.create!(name: "VoterThree", room: @room, role: User::PLAYER, status: UserStatus::Voting)

    Answer.where(game_prompt_id: @game_prompt.id).delete_all
    @own_answer = Answer.create!(user: @user, game: @game, game_prompt: @game_prompt, text: "Mine")
    @answer2 = Answer.create!(user: @player2, game: @game, game_prompt: @game_prompt, text: "Two")
    @answer3 = Answer.create!(user: @player3, game: @game, game_prompt: @game_prompt, text: "Three")

    resume_session_as(@room.code, @user.name)
  end

  def player_votes(user = @user)
    Vote.by_players.where(user: user, game_prompt: @game_prompt)
  end

  # Single-choice ballots

  test "a valid vote is stored once, finalizes the voter and redirects to results" do
    assert_difference("Vote.count", 1) do
      post votes_path, params: { answer_id: @answer2.id, game_prompt_id: @game_prompt.id }
    end

    vote = player_votes.sole
    assert_equal [ @answer2.id, @game.id, nil ], [ vote.answer_id, vote.game_id, vote.rank ]
    assert_equal UserStatus::Voted, @user.reload.status
    assert_redirected_to game_prompt_results_path(@game_prompt)
  end

  test "a repeated submission keeps the first ballot" do
    post votes_path, params: { answer_id: @answer2.id, game_prompt_id: @game_prompt.id }

    assert_no_difference("Vote.count") do
      post votes_path, params: { answer_id: @answer3.id, game_prompt_id: @game_prompt.id }
    end
    assert_equal [ @answer2.id ], player_votes.pluck(:answer_id)
    assert_redirected_to game_prompt_results_path(@game_prompt)
  end

  test "changing room voting style after a completed ballot preserves the ballot and its score" do
    post votes_path, params: { answer_id: @answer2.id, game_prompt_id: @game_prompt.id }
    original_vote_id = player_votes.sole.id
    assert_equal UserStatus::Voted, @user.reload.status

    creator = User.create!(name: "BallotSettingsHost", room: @room, role: User::CREATOR)
    resume_session_as(@room.code, creator.name)
    patch update_room_settings_path(@room), params: { room: { voting_style: "ranked_top_3" } }, as: :turbo_stream
    assert_equal "ranked_top_3", @room.reload.voting_style

    resume_session_as(@room.code, @user.name)
    get game_prompt_voting_path(@game_prompt)
    assert_redirected_to game_prompt_results_path(@game_prompt)
    assert_equal UserStatus::Voted, @user.reload.status

    assert_no_difference("Vote.count") do
      post votes_path, params: {
        game_prompt_id: @game_prompt.id,
        rankings: { "1" => @answer3.id.to_s, "2" => @answer2.id.to_s }
      }
    end
    assert_equal [ original_vote_id ], player_votes.pluck(:id)
    assert_equal [ @answer2.id ], Vote.valid_player_votes(room: @room, game_prompt: @game_prompt).pluck(:answer_id)

    SelectWinnerService.new(@game_prompt, @room).call
    assert_equal @answer2.id, Answer.find_by!(game_prompt: @game_prompt, won: true).id
    assert_equal 1, CreditsService.new(@game).call[:podium].find { |entry| entry[:user] == @player2 }[:points]
  end

  test "ranked ballot keeps its ranks and points after room switches to vote once" do
    @room.update!(voting_style: "ranked_top_3")
    @game.update!(voting_style: "ranked_top_3")
    post votes_path, params: {
      game_prompt_id: @game_prompt.id,
      rankings: { "1" => @answer2.id.to_s, "2" => @answer3.id.to_s }
    }
    original_vote_ids = player_votes.order(:rank).pluck(:id)
    assert_equal UserStatus::Voted, @user.reload.status

    creator = User.create!(name: "RankedSettingsHost", room: @room, role: User::CREATOR)
    resume_session_as(@room.code, creator.name)
    patch update_room_settings_path(@room), params: { room: { voting_style: "vote_once" } }, as: :turbo_stream
    assert_equal "vote_once", @room.reload.voting_style

    resume_session_as(@room.code, @user.name)
    get game_prompt_voting_path(@game_prompt)
    assert_redirected_to game_prompt_results_path(@game_prompt)
    assert_equal UserStatus::Voted, @user.reload.status

    assert_no_difference("Vote.count") do
      post votes_path, params: { answer_id: @answer3.id, game_prompt_id: @game_prompt.id }
    end
    assert_equal original_vote_ids, player_votes.order(:rank).pluck(:id)
    assert_equal [ 30, 20 ], Vote.valid_player_votes(room: @room, game_prompt: @game_prompt).order(:rank).map(&:points)

    SelectWinnerService.new(@game_prompt, @room).call
    assert_equal @answer2.id, Answer.find_by!(game_prompt: @game_prompt, won: true).id
    assert_equal [ [ @player2.id, 30 ], [ @player3.id, 20 ] ],
      CreditsService.new(@game).call[:podium].map { |entry| [ entry[:user].id, entry[:points] ] }
  end

  test "a vote for the player's own answer is rejected and a valid retry succeeds" do
    assert_no_difference("Vote.count") do
      post votes_path, params: { answer_id: @own_answer.id, game_prompt_id: @game_prompt.id }
    end
    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal PlayerBallotService::SELF_VOTE, flash[:alert]
    assert_equal UserStatus::Voting, @user.reload.status

    post votes_path, params: { answer_id: @answer2.id, game_prompt_id: @game_prompt.id }
    assert_equal [ @answer2.id ], player_votes.pluck(:answer_id)
  end

  test "a vote for an answer from another prompt is rejected and a valid retry succeeds" do
    other = Answer.create!(user: @player2, game: @game, game_prompt: game_prompts(:two), text: "Elsewhere")

    [ other.id, 999_999, "abc" ].each do |answer_id|
      assert_no_difference("Vote.count") do
        post votes_path, params: { answer_id: answer_id, game_prompt_id: @game_prompt.id }
      end
      assert_redirected_to game_prompt_voting_path(@game_prompt)
      assert_equal PlayerBallotService::MISMATCH, flash[:alert]
    end

    post votes_path, params: { answer_id: @answer3.id, game_prompt_id: @game_prompt.id }
    assert_equal [ @answer3.id ], player_votes.pluck(:answer_id)
  end

  test "malformed persisted ballots stay open and accept a valid retry" do
    foreign_answer = Answer.create!(user: @player2, game: @game,
      game_prompt: game_prompts(:two), text: "Other prompt")

    [ @own_answer, foreign_answer ].each do |bad_answer|
      bad_vote = Vote.create!(user: @user, answer: bad_answer, game: @game,
        game_prompt: @game_prompt, vote_type: "player")

      VoteSubmittedJob.perform_now(bad_vote)
      assert_equal UserStatus::Voting, @user.reload.status

      get game_prompt_voting_path(@game_prompt)
      assert_response :success
      assert_equal UserStatus::Voting, @user.reload.status

      post votes_path, params: { answer_id: @answer3.id, game_prompt_id: @game_prompt.id }
      assert_redirected_to game_prompt_results_path(@game_prompt)
      assert_equal [ @answer3.id ], player_votes.pluck(:answer_id)
      assert_equal UserStatus::Voted, @user.reload.status

      player_votes.delete_all
      @user.update!(status: UserStatus::Voting)
    end
  end

  test "an empty vote is rejected while choices exist" do
    assert_no_difference("Vote.count") do
      post votes_path, params: { game_prompt_id: @game_prompt.id }
    end
    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal UserStatus::Voting, @user.reload.status
  end

  test "a vote for a prompt that is not being voted on is rejected" do
    assert_no_difference("Vote.count") do
      post votes_path, params: { answer_id: @answer2.id, game_prompt_id: game_prompts(:two).id }
    end
    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal PlayerBallotService::CLOSED, flash[:alert]
  end

  test "a late vote after voting closed is rejected" do
    @room.update!(status: RoomStatus::Results)

    assert_no_difference("Vote.count") do
      post votes_path, params: { answer_id: @answer2.id, game_prompt_id: @game_prompt.id }
    end
    assert_equal PlayerBallotService::CLOSED, flash[:alert]
    assert_redirected_to game_prompt_results_path(@game_prompt)
    assert_equal UserStatus::Voting, @user.reload.status
  end

  test "the last ballot moves the room to results" do
    [ @player2, @player3 ].each { |p| p.update!(status: UserStatus::Voted) }

    post votes_path, params: { answer_id: @answer2.id, game_prompt_id: @game_prompt.id }

    assert_equal RoomStatus::Results, @room.reload.status
  end

  test "the queued job does not count a finalized ballot again" do
    post votes_path, params: { answer_id: @answer2.id, game_prompt_id: @game_prompt.id }

    assert_not GamePhasesService.new(@room).finalize_player_ballot(
      @user, expected_game_id: @game.id, expected_game_prompt_id: @game_prompt.id
    )
    assert_nothing_raised { VoteSubmittedJob.perform_now(player_votes.sole) }
    assert_equal [ 1, 3 ], @room.vote_progress
  end

  test "a player with no one else's answer submits an empty ballot and play continues" do
    @answer2.destroy!
    @answer3.destroy!
    [ @player2, @player3 ].each { |p| p.update!(status: UserStatus::Voted) }

    assert_no_difference("Vote.count") do
      post votes_path, params: { game_prompt_id: @game_prompt.id, answer_id: @own_answer.id }
    end
    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal PlayerBallotService::SELF_VOTE, flash[:alert]

    assert_no_difference("Vote.count") do
      post votes_path, params: { game_prompt_id: @game_prompt.id }
    end
    assert_equal UserStatus::Voted, @user.reload.status
    assert_equal RoomStatus::Results, @room.reload.status
  end

  # Ranked ballots

  test "a complete ranked ballot stores every rank" do
    @room.update!(voting_style: "ranked_top_3")
    @game.update!(voting_style: "ranked_top_3")

    assert_difference("Vote.count", 2) do
      post votes_path, params: {
        game_prompt_id: @game_prompt.id,
        rankings: { "1" => @answer3.id.to_s, "2" => @answer2.id.to_s, "3" => "" }
      }
    end

    assert_equal [ [ 1, @answer3.id ], [ 2, @answer2.id ] ], player_votes.order(:rank).pluck(:rank, :answer_id)
    assert_equal UserStatus::Voted, @user.reload.status
  end

  test "a partial ranked ballot stores nothing and a complete retry succeeds" do
    @room.update!(voting_style: "ranked_top_3")
    @game.update!(voting_style: "ranked_top_3")

    [
      { "1" => @answer2.id.to_s, "2" => "" },
      { "2" => @answer2.id.to_s, "3" => @answer3.id.to_s },
      { "1" => @answer2.id.to_s, "2" => @answer2.id.to_s },
      { "1" => @answer2.id.to_s, "2" => @own_answer.id.to_s }
    ].each do |rankings|
      assert_no_difference("Vote.count") do
        post votes_path, params: { game_prompt_id: @game_prompt.id, rankings: rankings }
      end
      assert_redirected_to game_prompt_voting_path(@game_prompt)
      assert_equal UserStatus::Voting, @user.reload.status
    end

    post votes_path, params: {
      game_prompt_id: @game_prompt.id,
      rankings: { "1" => @answer2.id.to_s, "2" => @answer3.id.to_s }
    }
    assert_equal 2, player_votes.count
    assert_equal UserStatus::Voted, @user.reload.status
  end

  test "voting page keeps a persisted partial ranked ballot open" do
    @room.update!(voting_style: "ranked_top_3")
    @game.update!(voting_style: "ranked_top_3")
    Vote.create!(user: @user, answer: @answer2, game: @game, game_prompt: @game_prompt,
      rank: 1, vote_type: "player")

    get game_prompt_voting_path(@game_prompt)

    assert_response :success
    assert_equal UserStatus::Voting, @user.reload.status
  end

  test "a persisted partial ranked ballot survives an invalid retry and accepts a complete one" do
    @room.update!(voting_style: "ranked_top_3")
    @game.update!(voting_style: "ranked_top_3")
    Vote.create!(user: @user, answer: @answer2, game: @game, game_prompt: @game_prompt,
      rank: 1, vote_type: "player")

    post votes_path, params: {
      game_prompt_id: @game_prompt.id,
      rankings: { "1" => @answer3.id.to_s, "2" => @own_answer.id.to_s }
    }
    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal [ [ 1, @answer2.id ] ], player_votes.order(:rank).pluck(:rank, :answer_id)

    post votes_path, params: {
      game_prompt_id: @game_prompt.id,
      rankings: { "1" => @answer3.id.to_s, "2" => @answer2.id.to_s }
    }

    assert_redirected_to game_prompt_results_path(@game_prompt)
    assert_equal [ [ 1, @answer3.id ], [ 2, @answer2.id ] ], player_votes.order(:rank).pluck(:rank, :answer_id)
    assert_equal UserStatus::Voted, @user.reload.status
  end

  test "ranked persisted votes with ineligible answers accept a complete retry" do
    @room.update!(voting_style: "ranked_top_3")
    @game.update!(voting_style: "ranked_top_3")
    foreign_answer = Answer.create!(user: @player2, game: @game,
      game_prompt: game_prompts(:two), text: "Other prompt")

    [ @own_answer, foreign_answer ].each do |bad_answer|
      Vote.create!(user: @user, answer: @answer2, game: @game,
        game_prompt: @game_prompt, rank: 1, vote_type: "player")
      bad_vote = Vote.create!(user: @user, answer: bad_answer, game: @game,
        game_prompt: @game_prompt, rank: 2, vote_type: "player")

      VoteSubmittedJob.perform_now(bad_vote)
      assert_equal UserStatus::Voting, @user.reload.status

      post votes_path, params: {
        game_prompt_id: @game_prompt.id,
        rankings: { "1" => @answer3.id.to_s, "2" => @answer2.id.to_s }
      }
      assert_redirected_to game_prompt_results_path(@game_prompt)
      assert_equal [ [ 1, @answer3.id ], [ 2, @answer2.id ] ], player_votes.order(:rank).pluck(:rank, :answer_id)
      assert_equal UserStatus::Voted, @user.reload.status

      player_votes.delete_all
      @user.update!(status: UserStatus::Voting)
    end
  end

  test "creator inactive player and player from another room cannot submit player votes" do
    creator = User.create!(name: "BallotHost", room: @room, role: User::CREATOR)
    outsider = users(:two)
    @player2.update!(is_active: false)

    [ creator, @player2 ].each do |user|
      resume_session_as(@room.code, user.name)
      assert_no_difference("Vote.count") do
        post votes_path, params: { game_prompt_id: @game_prompt.id, answer_id: @answer3.id }
      end
      assert_empty player_votes(user)
    end

    result = PlayerBallotService.new(room: @room, user: outsider, game_prompt_id: @game_prompt.id,
      answer_id: @answer3.id).call
    assert_instance_of PlayerBallotService::Rejected, result
    assert_empty player_votes(outsider)
  end

  test "a repeated ranked submission keeps the first ballot" do
    @room.update!(voting_style: "ranked_top_3")
    @game.update!(voting_style: "ranked_top_3")
    rankings = { "1" => @answer2.id.to_s, "2" => @answer3.id.to_s }
    post votes_path, params: { game_prompt_id: @game_prompt.id, rankings: rankings }

    assert_no_difference("Vote.count") do
      post votes_path, params: { game_prompt_id: @game_prompt.id, rankings: { "1" => @answer3.id.to_s, "2" => @answer2.id.to_s } }
    end
    assert_equal [ @answer2.id, @answer3.id ], player_votes.order(:rank).pluck(:answer_id)
  end
end

# Separate HTTP sessions on separate database connections submit the same
# player's ballot at the same moment.
class ConcurrentPlayerBallotTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    suffix = SecureRandom.hex(4)
    @room = Room.create!(code: "cb#{suffix}", status: RoomStatus::Voting, voting_style: "vote_once")
    @story = Story.create!(title: "CB #{suffix}", text: "test", original_text: "test", published: true)
    @game = Game.create!(story: @story, room: @room)
    @editor = Editor.create!(username: "cb#{suffix}", email: "cb#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @game_prompt = GamePrompt.create!(game: @game, order: 0, blank: Blank.create!(story: @story, tags: "noun"),
      prompt: Prompt.create!(description: "CB #{suffix}", tags: "noun", creator: @editor))
    @room.update!(current_game: @game)
    @game.update!(current_game_prompt: @game_prompt)
    @voter = User.create!(name: "CB1#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Voting)
    @other = User.create!(name: "CB2#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Voting)
    @third = User.create!(name: "CB3#{suffix}", room: @room, role: User::PLAYER, status: UserStatus::Voting)
    @answer_b = Answer.create!(user: @other, game: @game, game_prompt: @game_prompt, text: "b")
    @answer_c = Answer.create!(user: @third, game: @game, game_prompt: @game_prompt, text: "c")
  end

  teardown do
    Vote.where(game: @game).delete_all
    Answer.where(game: @game).delete_all
    Session.where(user: [ @voter, @other, @third ]).delete_all
    User.where(room: @room).delete_all
    @room.update_columns(current_game_id: nil)
    @game.update_columns(current_game_prompt_id: nil)
    GamePrompt.where(game: @game).delete_all
    @game.destroy
    Prompt.where(creator: @editor).delete_all
    Blank.where(story: @story).delete_all
    @story.destroy
    @editor.destroy
    @room.destroy
  end

  test "voting GET cannot overwrite a ballot finalized by a concurrent POST" do
    @voter.update_columns(status: UserStatus::Answering)
    page = ActionDispatch::Integration::Session.new(Rails.application)
    ballot = ActionDispatch::Integration::Session.new(Rails.application)
    [ page, ballot ].each { |session| session.post "/session/resume", params: { code: @room.code, name: @voter.name } }

    entered = Queue.new
    release = Queue.new
    finished = Queue.new
    voter_id = @voter.id
    original_update = User.instance_method(:update!)
    User.define_method(:update!) do |attributes|
      if id == voter_id && attributes[:status] == UserStatus::Voting
        entered << true
        release.pop
      end
      original_update.bind_call(self, attributes)
    end

    begin
      page_request = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { page.get "/game_prompts/#{@game_prompt.id}/voting" }
      end
      Timeout.timeout(10) { entered.pop }
      ballot_request = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ballot.post "/vote", params: { game_prompt_id: @game_prompt.id, answer_id: @answer_b.id }
          finished << true
        end
      end
      begin
        Timeout.timeout(1) { finished.pop }
      rescue Timeout::Error
        # The room lock keeps the POST pending until the GET releases it.
      end
    ensure
      release << true
      page_request&.value
      ballot_request&.value
      User.define_method(:update!, original_update)
    end

    assert_equal UserStatus::Voted, @voter.reload.status
    assert_equal 1, Vote.by_players.where(user: @voter, game_prompt: @game_prompt).count
  end

  test "overlapping submissions for different answers count once" do
    sessions = 2.times.map do
      session = ActionDispatch::Integration::Session.new(Rails.application)
      session.post "/session/resume", params: { code: @room.code, name: @voter.name }
      session
    end

    arrivals = 0
    mutex = Mutex.new
    condition = ConditionVariable.new
    original_call = PlayerBallotService.instance_method(:call)
    PlayerBallotService.define_method(:call) do
      mutex.synchronize do
        arrivals += 1
        condition.broadcast if arrivals == 2
        Timeout.timeout(10) { condition.wait(mutex) until arrivals == 2 }
      end
      original_call.bind_call(self)
    end

    begin
      threads = sessions.zip([ @answer_b, @answer_c ]).map do |session, answer|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            session.post "/vote", params: { game_prompt_id: @game_prompt.id, answer_id: answer.id }
            session.response.location
          end
        end
      end
      locations = threads.map(&:value)
    ensure
      PlayerBallotService.define_method(:call, original_call)
    end

    assert_equal 1, Vote.by_players.where(user: @voter, game_prompt: @game_prompt).count
    assert locations.all? { |location| location.end_with?("/game_prompts/#{@game_prompt.id}/results") }
    assert_equal UserStatus::Voted, @voter.reload.status
    assert_equal [ 1, 3 ], @room.reload.vote_progress
  end
end

class AudienceVotesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @room = rooms(:one)
    @game = games(:one)
    @game_prompt = game_prompts(:one)

    @room.update!(current_game_id: @game.id, status: RoomStatus::Voting)
    @game.update!(current_game_prompt_id: @game_prompt.id, next_game_phase_time: 30.seconds.from_now)

    # Create two answers from different players for voting
    @player1 = users(:one)
    @player1.update!(room_id: @room.id)
    @player2 = users(:two)
    @player2.update!(room_id: @room.id)

    Answer.where(game_prompt_id: @game_prompt.id, game_id: @game.id).delete_all
    @answer1 = Answer.create!(user: @player1, game: @game, game_prompt: @game_prompt, text: "Answer A")
    @answer2 = Answer.create!(user: @player2, game: @game, game_prompt: @game_prompt, text: "Answer B")

    # Create audience user and authenticate
    @audience_user = User.create!(name: "AudienceVoter", room: @room, role: User::AUDIENCE)
    resume_session_as(@room.code, @audience_user.name)
  end

  test "audience create submits kudos and redirects" do
    assert_difference("Vote.count", 5) do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        kudos: { @answer1.id.to_s => "3", @answer2.id.to_s => "2" }
      }
    end
    assert_response :redirect
  end

  test "audience kudos values are clamped to max" do
    post "/vote", params: {
      game_prompt_id: @game_prompt.id,
      kudos: { @answer1.id.to_s => "999" }
    }

    votes = Vote.where(user: @audience_user, game_prompt: @game_prompt)
    assert votes.count <= Vote::MAX_AUDIENCE_KUDOS
  end

  test "audience votes rejected when total kudos exceed max" do
    assert_no_difference("Vote.count") do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        kudos: { @answer1.id.to_s => Vote::MAX_AUDIENCE_KUDOS.to_s, @answer2.id.to_s => "1" }
      }
    end
  end

  test "audience votes rejected when total kudos is zero" do
    assert_no_difference("Vote.count") do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        kudos: { @answer1.id.to_s => "0", @answer2.id.to_s => "0" }
      }
    end
  end

  test "audience duplicate submission prevented" do
    Vote.create!(answer: @answer1, user: @audience_user, game: @game, game_prompt: @game_prompt, vote_type: "audience")

    assert_no_difference("Vote.count") do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        kudos: { @answer1.id.to_s => "3" }
      }
    end
  end

  test "audience votes rejected for invalid answer_id" do
    assert_no_difference("Vote.count") do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        kudos: { "999999" => "3" }
      }
    end
  end

  test "audience votes rejected with non-hash kudos param" do
    assert_no_difference("Vote.count") do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        kudos: "not_a_hash"
      }
    end
    assert_response :redirect
  end

  test "audience votes rejected when game_prompt not in current game" do
    other_game_prompt = game_prompts(:two)
    # Ensure the other game_prompt belongs to a different game
    other_game = games(:two)
    other_game_prompt.update!(game_id: other_game.id)

    assert_no_difference("Vote.count") do
      post "/vote", params: {
        game_prompt_id: other_game_prompt.id,
        kudos: { @answer1.id.to_s => "3" }
      }
    end
    assert_response :redirect
  end
end
