require "test_helper"
require "minitest/stub_any_instance"

class VotesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @room = rooms(:one)
    @user = users(:one)
    @game = games(:one)
    @game_prompt = game_prompts(:one)
    @answer = answers(:one)

    # Set up the room with the current game
    @room.update!(current_game_id: @game.id, status: RoomStatus::Voting)
    @game.update!(current_game_prompt_id: @game_prompt.id)
    @user.update!(room_id: @room.id)
    resume_session_as(@room.code, @user.name)
  end

  # Tests for VotesController#create - successful vote submission

  test "create should save a new vote when valid" do
    assert_difference("Vote.count", 1) do
      post "/vote", params: {
        answer_id: @answer.id,
        game_prompt_id: @game_prompt.id
      }
    end
  end

  test "create should associate vote with correct answer" do
    post "/vote", params: {
      answer_id: @answer.id,
      game_prompt_id: @game_prompt.id
    }

    vote = Vote.last
    assert_equal @answer.id, vote.answer_id
  end

  test "create should associate vote with current user" do
    post "/vote", params: {
      answer_id: @answer.id,
      game_prompt_id: @game_prompt.id
    }

    vote = Vote.last
    assert_equal @user.id, vote.user_id
  end

  test "create should associate vote with current game" do
    post "/vote", params: {
      answer_id: @answer.id,
      game_prompt_id: @game_prompt.id
    }

    vote = Vote.last
    assert_equal @game.id, vote.game_id
  end

  test "create should associate vote with correct game prompt" do
    post "/vote", params: {
      answer_id: @answer.id,
      game_prompt_id: @game_prompt.id
    }

    vote = Vote.last
    assert_equal @game_prompt.id, vote.game_prompt_id
  end

  test "create should redirect to results page after successful vote" do
    post "/vote", params: {
      answer_id: @answer.id,
      game_prompt_id: @game_prompt.id
    }

    assert_redirected_to controller: "game_prompts", action: "results", id: @game_prompt.id
  end

  # Tests for VotesController#create - duplicate vote prevention

  test "create should not save duplicate vote for same user, answer, game, and game_prompt" do
    # Create initial vote
    Vote.create!(
      answer_id: @answer.id,
      user_id: @user.id,
      game_id: @game.id,
      game_prompt_id: @game_prompt.id
    )

    # Attempt to create duplicate vote
    assert_no_difference("Vote.count") do
      post votes_path, params: {
        answer_id: @answer.id,
        game_prompt_id: @game_prompt.id
      }
    end
  end

  test "create should redirect to results page when vote already exists" do
    # Create initial vote
    Vote.create!(
      answer_id: @answer.id,
      user_id: @user.id,
      game_id: @game.id,
      game_prompt_id: @game_prompt.id
    )

    # Attempt duplicate vote
    post votes_path, params: {
      answer_id: @answer.id,
      game_prompt_id: @game_prompt.id
    }

    assert_redirected_to controller: "game_prompts", action: "results", id: @game_prompt.id
  end

  # Tests for VotesController#create - redirect to results when all users voted

  test "create should redirect to results when all users in room have voted" do
    # Create another user in the same room
    user2 = User.create!(name: "TestUser2", room_id: @room.id)

    # User 1 votes (via the post request)
    post votes_path, params: {
      answer_id: @answer.id,
      game_prompt_id: @game_prompt.id
    }

    # User 2 votes
    Vote.create!(
      answer_id: @answer.id,
      user_id: user2.id,
      game_id: @game.id,
      game_prompt_id: @game_prompt.id
    )

    # Verify redirect happens
    assert_redirected_to controller: "game_prompts", action: "results", id: @game_prompt.id
  end

  test "create should redirect to results when vote count equals user count" do
    # Pre-create votes for all users except current user
    # Room has 1 user (@user) in setup

    # Now submit the final vote
    users_count = User.where(room_id: @room.id).count
    Vote.new(
      user_id: 1,
      game: @answer.game,
      answer: @answer,
      game_prompt: @game_prompt
    ).save!
    post votes_path, params: {
      answer_id: @answer.id,
      game_prompt_id: @game_prompt.id
    }

    # Since all users have now voted, should redirect to results
    votes_count = Vote.where(game_prompt: @game_prompt).count
    assert votes_count >= users_count

    assert_redirected_to controller: "game_prompts", action: "results", id: @game_prompt.id
  end

  # Tests for VotesController#create - failed vote scenarios
  test "create should redirect to prompt show page when vote fails to save v2" do
    # Force a validation failure by temporarily patching the save method
    Vote.stub_any_instance :save, false do
      post "/vote", params: {
        answer_id: @answer.id,
        game_prompt_id: @game_prompt.id
      }

      assert_redirected_to controller: "game_prompts", action: "show", id: @game_prompt.id
    end
  end

  test "create should trigger VoteSubmittedJob after vote is created" do
    assert_enqueued_with(job: VoteSubmittedJob) do
      post votes_path, params: {
        answer_id: @answer.id,
        game_prompt_id: @game_prompt.id
      }
    end
  end

  test "single player vote is rejected after Results" do
    @room.update!(status: RoomStatus::Results)

    assert_no_difference("Vote.count") do
      post votes_path, params: { answer_id: @answer.id, game_prompt_id: @game_prompt.id }
    end

    assert_redirected_to game_prompt_results_path(@game_prompt)
  end

  test "player vote for an old prompt is rejected while another prompt is Voting" do
    @game.update!(current_game_prompt_id: game_prompts(:two).id)

    assert_no_difference("Vote.count") do
      post votes_path, params: { answer_id: @answer.id, game_prompt_id: @game_prompt.id }
    end
  end

  # Ranked voting tests

  test "ranked voting creates votes with correct ranks" do
    @room.update!(voting_style: "ranked_top_3")
    # Create a second answer to rank
    user2 = User.create!(name: "RankedUser2", room_id: @room.id)
    answer2 = Answer.create!(
      text: "Second answer",
      user_id: user2.id,
      game_id: @game.id,
      game_prompt_id: @game_prompt.id
    )

    assert_difference("Vote.count", 2) do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        rankings: { "1" => @answer.id.to_s, "2" => answer2.id.to_s }
      }
    end

    votes = Vote.where(user_id: @user.id, game_prompt_id: @game_prompt.id).order(:rank)
    assert_equal 1, votes.first.rank
    assert_equal @answer.id, votes.first.answer_id
    assert_equal 2, votes.second.rank
    assert_equal answer2.id, votes.second.answer_id
  end

  test "ranked voting skips blank rank entries" do
    @room.update!(voting_style: "ranked_top_3")

    assert_difference("Vote.count", 1) do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        rankings: { "1" => @answer.id.to_s, "2" => "", "3" => "" }
      }
    end

    vote = Vote.find_by(user_id: @user.id, game_prompt_id: @game_prompt.id)
    assert_equal 1, vote.rank
    assert_equal @answer.id, vote.answer_id
  end

  test "ranked voting rejects an empty ballot with a distinct no-choice message" do
    @room.update!(voting_style: "ranked_top_3")

    assert_no_difference("Vote.count") do
      post "/vote", params: { game_prompt_id: @game_prompt.id, rankings: { "1" => "", "2" => "", "3" => "" } }
    end

    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal VotesController::EMPTY_BALLOT_ERROR, flash[:alert]
  end

  test "ranked voting rejects a ballot with no rankings param" do
    @room.update!(voting_style: "ranked_top_3")

    assert_no_difference("Vote.count") do
      post "/vote", params: { game_prompt_id: @game_prompt.id }
    end

    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal VotesController::EMPTY_BALLOT_ERROR, flash[:alert]
  end

  test "ranked voting rejects the same answer in two ranks" do
    @room.update!(voting_style: "ranked_top_3")

    assert_no_difference("Vote.count") do
      post "/vote", params: { game_prompt_id: @game_prompt.id, rankings: { "1" => @answer.id.to_s, "2" => @answer.id.to_s } }
    end

    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal VotesController::MISMATCHED_BALLOT_ERROR, flash[:alert]
  end

  test "ranked voting rejects ranks outside the visible slots" do
    @room.update!(voting_style: "ranked_top_3")

    [ "0", "4", "first" ].each do |rank|
      assert_no_difference("Vote.count") do
        post "/vote", params: { game_prompt_id: @game_prompt.id, rankings: { rank => @answer.id.to_s } }
      end
      assert_equal VotesController::MISMATCHED_BALLOT_ERROR, flash[:alert], "rank #{rank.inspect}"
    end
  end

  test "ranked voting rejects answers from another prompt" do
    @room.update!(voting_style: "ranked_top_3")

    assert_no_difference("Vote.count") do
      post "/vote", params: { game_prompt_id: @game_prompt.id, rankings: { "1" => answers(:two).id.to_s } }
    end

    assert_redirected_to game_prompt_voting_path(@game_prompt)
    assert_equal VotesController::MISMATCHED_BALLOT_ERROR, flash[:alert]
  end

  test "ranked player votes are rejected after Results" do
    @room.update!(voting_style: "ranked_top_3", status: RoomStatus::Results)

    assert_no_difference("Vote.count") do
      post votes_path, params: { game_prompt_id: @game_prompt.id, rankings: { "1" => @answer.id.to_s } }
    end

    assert_redirected_to game_prompt_results_path(@game_prompt)
  end

  test "ranked voting duplicate submission redirects without creating new votes" do
    @room.update!(voting_style: "ranked_top_3")
    # Pre-create a ranked vote
    Vote.create!(
      answer_id: @answer.id,
      user_id: @user.id,
      game_id: @game.id,
      game_prompt_id: @game_prompt.id,
      rank: 1,
      vote_type: "player"
    )

    assert_no_difference("Vote.count") do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        rankings: { "1" => @answer.id.to_s }
      }
    end

    assert_redirected_to controller: "game_prompts", action: "results", id: @game_prompt.id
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

  test "audience kudos remain available during Results" do
    @room.update!(status: RoomStatus::Results)

    assert_difference("Vote.by_audience.count", 2) do
      post "/vote", params: {
        game_prompt_id: @game_prompt.id,
        kudos: { @answer1.id.to_s => "2" }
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
