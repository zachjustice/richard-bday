class AnsweringTimesUpJob < ApplicationJob
  def perform(room, game_prompt_id, game_id = nil)
    game_id ||= GamePrompt.find_by(id: game_prompt_id)&.game_id
    room.reload
    # Make sure this job is still valid.
    # The room status should be "answering"
    # and the game_prompt_id arg should match the current_game_prompt_id on the current_game
    if room.status == RoomStatus::Answering && room.current_game_id == game_id &&
      room.current_game&.current_game_prompt_id == game_prompt_id
      GamePhasesService.new(room).move_to_voting(expected_game_id: game_id, expected_game_prompt_id: game_prompt_id)
    end
  end
end
