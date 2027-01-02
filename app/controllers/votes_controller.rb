class VotesController < ApplicationController
  include GamePhaseNavigation

  EMPTY_BALLOT_ERROR = "Rank at least one answer before submitting.".freeze
  MISMATCHED_BALLOT_ERROR = "Your rankings didn't match the answers on screen. Please rank them again.".freeze

  def create
    if @current_user.audience?
      create_audience_votes
    elsif @current_room.ranked_voting?
      create_ranked_votes
    else
      create_single_vote
    end
  end

  private

  def create_audience_votes
    result = AudienceVoteService.new(
      user: @current_user,
      game_prompt_id: params[:game_prompt_id],
      kudos_params: params[:kudos],
      room: @current_room
    ).call

    case result
    in AudienceVoteService::Success
      turbo_nav_or_redirect_to game_prompt_results_path(params[:game_prompt_id])
    in AudienceVoteService::Failure(error:) if error
      flash[error.include?("already") ? :notice : :alert] = error
      turbo_nav_or_redirect_to path_for_current_phase(@current_room, @current_user)
    else
      turbo_nav_or_redirect_to path_for_current_phase(@current_room, @current_user)
    end
  end

  def create_single_vote
    game_prompt_id = params[:game_prompt_id].to_i
    expected_game_id = @current_room.current_game_id
    successful = false
    exists = false
    error = nil
    round_open = false

    @current_room.with_lock do
      round_open = @current_room.accepting_votes_for?(expected_game_id, game_prompt_id)
      next unless round_open

      exists = Vote.exists?(user_id: @current_user.id, game_prompt_id: game_prompt_id, vote_type: "player")
      next if exists

      vote = Vote.new(
        answer_id: params[:answer_id],
        user_id: @current_user.id,
        game_id: @current_room.current_game_id,
        game_prompt_id: game_prompt_id,
        rank: nil,
        vote_type: "player"
      )
      successful = vote.save
      error = vote.errors
    end

    unless round_open
      flash[:alert] = "This round is closed. Your vote was not saved."
      return turbo_nav_or_redirect_to path_for_current_phase(@current_room, @current_user)
    end

    users_in_room = User.players.where(room_id: @current_room.id).count
    submitted_votes_count = User.players.where(room_id: @current_room.id, status: UserStatus::Voted).count
    redirect_to_results = submitted_votes_count >= users_in_room

    if successful || exists || redirect_to_results
      turbo_nav_or_redirect_to game_prompt_results_path(game_prompt_id)
    else
      flash[:alert] = error.full_messages.join(" ")
      turbo_nav_or_redirect_to game_prompt_path(game_prompt_id)
    end
  end

  def create_ranked_votes
    rankings = ranked_ballot_params
    game_prompt_id = params[:game_prompt_id].to_i
    expected_game_id = @current_room.current_game_id
    round_open = false
    ballot_error = nil

    begin
      @current_room.with_lock do
        round_open = @current_room.accepting_votes_for?(expected_game_id, game_prompt_id)
        next unless round_open

        existing_votes = Vote.where(user_id: @current_user.id, game_prompt_id: game_prompt_id, vote_type: "player")
        next if existing_votes.exists?

        ballot_error = ranked_ballot_error(rankings, game_prompt_id)
        next if ballot_error

        rankings.each do |rank, answer_id|
          Vote.create!(
            answer_id: answer_id,
            user_id: @current_user.id,
            game_id: @current_room.current_game_id,
            game_prompt_id: game_prompt_id,
            rank: rank,
            vote_type: "player"
          )
        end
      end

      unless round_open
        flash[:alert] = "This round is closed. Your vote was not saved."
        return turbo_nav_or_redirect_to path_for_current_phase(@current_room, @current_user)
      end

      if ballot_error
        flash[:alert] = ballot_error
        return turbo_nav_or_redirect_to game_prompt_voting_path(game_prompt_id)
      end

      turbo_nav_or_redirect_to game_prompt_results_path(game_prompt_id)
    rescue ActiveRecord::RecordInvalid => e
      flash[:alert] = e.message
      turbo_nav_or_redirect_to game_prompt_voting_path(game_prompt_id)
    end
  end

  # Returns [[rank, answer_id], ...] for the filled ranks, sorted by rank.
  # Malformed ranks are kept as nil so validation can reject the ballot.
  def ranked_ballot_params
    raw = params[:rankings]
    raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
    return [] unless raw.is_a?(Hash)

    raw.filter_map do |rank, answer_id|
      next if answer_id.blank?
      rank = Integer(rank.to_s, exception: false)
      answer_id = Integer(answer_id.to_s, exception: false)
      [ rank, answer_id ]
    end.sort_by { |rank, _| rank.to_i }
  end

  def ranked_ballot_error(rankings, game_prompt_id)
    return EMPTY_BALLOT_ERROR if rankings.empty?

    ranks = rankings.map(&:first)
    answer_ids = rankings.map(&:last)
    return MISMATCHED_BALLOT_ERROR if ranks.any? { |rank| rank.nil? || rank < 1 || rank > @current_room.max_ranks }
    return MISMATCHED_BALLOT_ERROR if answer_ids.any?(&:nil?)
    return MISMATCHED_BALLOT_ERROR if ranks.uniq.size != ranks.size || answer_ids.uniq.size != answer_ids.size

    valid_count = Answer.where(id: answer_ids, game_id: @current_room.current_game_id, game_prompt_id: game_prompt_id).count
    MISMATCHED_BALLOT_ERROR if valid_count != answer_ids.size
  end
end
