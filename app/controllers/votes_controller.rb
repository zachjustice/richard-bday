class VotesController < ApplicationController
  include GamePhaseNavigation

  def create
    if @current_user.audience?
      create_audience_votes
    else
      create_player_ballot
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

  def create_player_ballot
    game_prompt_id = params[:game_prompt_id]
    result = PlayerBallotService.new(
      room: @current_room,
      user: @current_user,
      game_prompt_id: game_prompt_id,
      answer_id: params[:answer_id],
      rankings: params[:rankings]
    ).call

    case result
    in PlayerBallotService::Accepted
      turbo_nav_or_redirect_to game_prompt_results_path(game_prompt_id)
    in PlayerBallotService::Rejected(error:, closed: true)
      flash[:alert] = error
      turbo_nav_or_redirect_to path_for_current_phase(@current_room.reload, @current_user.reload)
    in PlayerBallotService::Rejected(error:)
      flash[:alert] = error
      turbo_nav_or_redirect_to game_prompt_voting_path(game_prompt_id)
    end
  end
end
