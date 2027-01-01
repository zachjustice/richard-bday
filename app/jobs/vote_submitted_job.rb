class VoteSubmittedJob < ApplicationJob
  # Safety net for player votes written outside PlayerBallotService. Finalizing
  # is idempotent, so a ballot the service already finalized is not recounted.
  def perform(vote)
    # Audience votes are cosmetic - skip status updates and auto-advance
    return if vote.audience?

    GamePhasesService.new(vote.game.room).finalize_player_ballot(
      vote.user, expected_game_id: vote.game_id, expected_game_prompt_id: vote.game_prompt_id
    )
  end
end
