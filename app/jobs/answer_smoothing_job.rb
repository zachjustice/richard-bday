# Writes the smoothed version of a winning answer.
#
# `revision` is the answer revision the job was enqueued for. The result is
# saved only if the answer still has that revision and the text that was
# smoothed, and it has no smoothed_text yet. A late result cannot replace a
# newer answer or an earlier smoothed result.
#
# The final story is rendered from display_text on every request. Once the
# room reaches the endgame for this game, or moves on to another game, the
# result is discarded so every display keeps showing the same text.
class AnswerSmoothingJob < ApplicationJob
  queue_as :default

  ATTEMPTS = 3

  # Transient API failures are retried. When retries run out, nothing is saved
  # and display_text keeps showing the original answer.
  retry_on(*AnswerSmoothingService::TRANSIENT_ERRORS, wait: :polynomially_longer, attempts: ATTEMPTS) do |job, error|
    answer = job.arguments.first
    Rails.logger.warn(
      "[AnswerSmoothingJob] Giving up on answer #{answer.id} after #{job.executions} attempts " \
      "(#{error.class}: #{error.message}); keeping the original text"
    )
  end

  def perform(answer, revision = nil)
    revision ||= answer.revision
    return unless writable?(answer, revision)

    original_text = answer.text
    smoothed_text = AnswerSmoothingService.new(answer).call

    # The original text is the fallback, and display_text already shows it.
    return if smoothed_text.blank? || smoothed_text == original_text

    save_result(answer, revision, original_text, smoothed_text)
  end

  private

  def writable?(answer, revision)
    answer.revision == revision && answer.won? && answer.smoothed_text.blank? &&
      answer.game.room.smooth_answers?
  end

  def save_result(answer, revision, original_text, smoothed_text)
    room = answer.game.room
    saved = false

    # Room status changes happen under this lock, so the endgame check and the
    # write cannot interleave with the switch to the final story.
    room.with_lock do
      next unless room.current_game_id == answer.game_id
      next if FinalStoryService::ENDGAME_STATUSES.include?(room.status)

      # update_all skips callbacks, so this does not enqueue AnswerSubmittedJob.
      # It matches only if the answer is still the version that was smoothed.
      saved = Answer.where(id: answer.id, revision: revision, text: original_text, won: true)
        .where(smoothed_text: [ nil, "" ])
        .update_all([ "smoothed_text = ?, updated_at = ?", smoothed_text, Time.current ]) == 1
    end

    if saved
      answer.smoothed_text = smoothed_text
    else
      Rails.logger.info("[AnswerSmoothingJob] Discarded a stale result for answer #{answer.id}")
    end
    saved
  end
end
