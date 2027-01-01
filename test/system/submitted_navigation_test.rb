require "application_system_test_case"

class SubmittedNavigationTest < ApplicationSystemTestCase
  test "a player catches up after missing both voting and results broadcasts" do
    room = rooms(:one)
    visit new_session_path
    fill_in "name", with: "LastPlayer"
    fill_in "code", with: room.code
    click_button "Join Game"
    assert_text "LastPlayer"

    game = games(:one)
    prompt = game_prompts(:one)
    game.update!(current_game_prompt: prompt)
    room.update!(current_game: game, status: RoomStatus::Answering)
    visit game_prompt_waiting_path(prompt)
    assert_text "Answer submitted"

    # Change persisted phases without sending a Turbo Stream. Both should
    # recover before the five-second background polling interval.
    room.update!(status: RoomStatus::Voting)
    assert_current_path game_prompt_voting_path(prompt), wait: 3
    visit game_prompt_results_path(prompt)
    assert_text "Counting Votes"
    room.update!(status: RoomStatus::Results)
    assert_text "Round Complete!", wait: 3
  end
end
