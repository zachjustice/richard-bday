require "application_system_test_case"

class HostLayoutTest < ApplicationSystemTestCase
  test "the host can read each active phase on a phone and a shared screen" do
    visit create_room_path
    click_button "Start a Game"
    assert_text "C'MON, GET IN HERE!"

    room = Room.last
    game = games(:one)
    game.update!(room: room, current_game_prompt: game_prompts(:one), next_game_phase_time: 3.minutes.from_now)
    users(:one).update!(room: room)

    %w[Mo Bea].each do |name|
      player = User.create!(name: name, room: room)
      Answer.create!(game: game, game_prompt: game.current_game_prompt, user: player, text: "Another answer")
    end

    [ RoomStatus::Answering, RoomStatus::Voting, RoomStatus::Results, RoomStatus::FinalResults ].each do |phase|
      room.update!(current_game: game, status: phase)
      visit room_status_path(room)
      assert_selector "#game-progress-sidebar"

      [ 320, 480, 1350 ].each do |width|
        page.current_window.resize_to(width, 850)
        assert page.evaluate_script(<<~JS), "Clipped host content at #{width}px in #{phase}"
          (() => {
            const panel = document.querySelector("#turbo-target-status-page")
            const rect = panel.getBoundingClientRect()
            const sidebar = document.querySelector("#game-progress-sidebar").getBoundingClientRect()
            const fits = rect.left >= 0 && rect.right <= innerWidth && panel.scrollWidth <= panel.clientWidth
            return fits && (innerWidth < 1024 ? sidebar.bottom <= rect.top : sidebar.right <= rect.left)
          })()
        JS
      end
    end
  ensure
    page.current_window.resize_to(1400, 1400)
  end
end
