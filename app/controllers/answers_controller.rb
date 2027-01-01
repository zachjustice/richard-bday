class AnswersController < ApplicationController
  include GamePhaseNavigation

  def create
    if @current_user.audience?
      turbo_nav_or_redirect_to game_prompt_waiting_path(params[:prompt_id])
      return
    end

    game_prompt_id = params[:prompt_id].to_i
    answer = nil
    saved = false
    round_open = false

    # Hold the room lock so the round cannot close between the check and the
    # write. The submission job is enqueued after this transaction commits.
    @current_room.with_lock do
      round_open = @current_room.accepting_answers_for?(@current_room.current_game_id, game_prompt_id)
      next unless round_open

      answer = Answer.find_or_initialize_by(
        game_prompt_id: game_prompt_id,
        user_id: @current_user.id,
        game_id: @current_room.current_game_id
      )
      answer.text = params[:text]
      # Bump on every submission, even with unchanged text, so a fresh job runs
      # and older queued jobs for this answer become stale.
      answer.revision += 1
      saved = answer.save
    end

    unless round_open
      flash[:alert] = "This round is closed. Your answer was not saved."
      return turbo_nav_or_redirect_to path_for_current_phase(@current_room, @current_user)
    end

    if !saved
      flash[:alert] = answer.errors.full_messages.join(", ")
      return turbo_nav_or_redirect_to game_prompt_path(game_prompt_id)
    end

    # AnswerSubmittedJob owns the phase change. Until it runs, requesting
    # voting would send the last player back to the form. The waiting action
    # already redirects to voting if the job finishes before the next GET.
    turbo_nav_or_redirect_to game_prompt_waiting_path(game_prompt_id)
  end
end
