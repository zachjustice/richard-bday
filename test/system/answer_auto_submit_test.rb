require "application_system_test_case"

# The answer form submits nonblank text once when the countdown expires.
class AnswerAutoSubmitTest < ApplicationSystemTestCase
  setup do
    @room = rooms(:one)
    @game = games(:one)
    @prompt = game_prompts(:one)
  end

  test "nonblank text is submitted once when the countdown reaches zero" do
    join_and_open_prompt(seconds_left: 2)
    fill_in "answer-text", with: "Timed answer"
    count_submissions

    assert_text "Answer submitted", wait: 8
    assert_equal "Timed answer", player_answer&.text
    assert_equal 1, submission_count
  end

  test "blank text is not submitted at zero" do
    join_and_open_prompt(seconds_left: 1)
    fill_in "answer-text", with: "   "
    count_submissions

    sleep 2.5
    assert_current_path game_prompt_path(@prompt)
    assert_equal 0, submission_count
    assert_nil player_answer
  end

  test "a manual submit is not followed by a timed submit" do
    join_and_open_prompt(seconds_left: 3)
    fill_in "answer-text", with: "Manual answer"
    count_submissions
    # Keep the form on screen after the manual submit so a later timed submit
    # would be observed instead of being torn down by navigation.
    page.execute_script(<<~JS)
      document.querySelector("form[action='/answer']").addEventListener("submit", (event) => event.preventDefault())
    JS
    click_button "Submit Answer"

    sleep 4
    assert_equal 1, submission_count
    assert_nil player_answer
  end

  test "leaving the page before zero causes no submission" do
    join_and_open_prompt(seconds_left: 1)
    fill_in "answer-text", with: "Abandoned answer"
    count_submissions
    page.execute_script("window.Turbo.visit('#{new_session_path}')")

    sleep 2.5
    assert_nil player_answer
  end

  private

  def join_and_open_prompt(seconds_left:)
    visit new_session_path
    fill_in "name", with: "TimedPlayer"
    fill_in "code", with: @room.code
    click_button "Join Game"
    assert_text "TimedPlayer"

    @game.update!(
      current_game_prompt: @prompt,
      next_game_phase_time: Time.now + seconds_left.seconds + GameConstants::COUNTDOWN_FORGIVENESS_SECONDS
    )
    @room.update!(current_game: @game, status: RoomStatus::Answering)
    visit game_prompt_path(@prompt)
    assert_selector "[data-controller='auto-submitter']"
  end

  def count_submissions
    page.execute_script(<<~JS)
      window.__answerSubmits = 0
      document.querySelector("form[action='/answer']").addEventListener("submit", () => window.__answerSubmits += 1)
    JS
  end

  def submission_count
    page.evaluate_script("window.__answerSubmits")
  end

  def player_answer
    user = User.find_by(name: "TimedPlayer", room: @room)
    Answer.find_by(user: user, game_prompt: @prompt, game: @game)
  end
end
