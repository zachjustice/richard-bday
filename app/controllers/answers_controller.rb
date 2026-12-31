class AnswersController < ApplicationController
  def create
    if @current_user.audience?
      turbo_nav_or_redirect_to game_prompt_waiting_path(params[:prompt_id])
      return
    end

    answer = Answer.find_or_initialize_by(
      game_prompt_id: params[:prompt_id],
      user_id: @current_user.id,
      game_id: @current_room.current_game_id
    )
    answer.text = params[:text]

    if !answer.save
      flash[:alert] = answer.errors.full_messages.join(", ")
      return turbo_nav_or_redirect_to game_prompt_path(params[:prompt_id])
    end

    # AnswerSubmittedJob owns the phase change. Until it runs, requesting
    # voting would send the last player back to the form. The waiting action
    # already redirects to voting if the job finishes before the next GET.
    turbo_nav_or_redirect_to game_prompt_waiting_path(params[:prompt_id])
  end
end
