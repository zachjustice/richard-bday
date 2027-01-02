require "application_system_test_case"

class RoamingAvatarsTest < ApplicationSystemTestCase
  setup do
    @room = Room.create!(
      code: Room.generate_unique_code,
      discord_instance_id: "test-avatars",
      discord_channel_id: "ch-avatars",
      is_discord_activity: true,
      status: RoomStatus::WaitingRoom
    )
    User.create!(name: "Creator-#{@room.code}", room_id: @room.id, role: User::CREATOR)
    @player1 = User.create!(name: "Alice", room_id: @room.id, role: User::NAVIGATOR, discord_id: "d1", discord_username: "alice")
    @player2 = User.create!(name: "Bob", room_id: @room.id, role: User::PLAYER, discord_id: "d2", discord_username: "bob")
  end

  test "floating avatars appear for users in the room" do
    visit_as_discord_user(@player1, show_room_path)

    assert_text "Welcome, Alice!"
    assert_selector "div#roaming-avatars", visible: :all, wait: 5
    assert_selector "div.roaming-avatar", minimum: 1, wait: 5
  end

  test "floating avatars have accessible labels" do
    visit_as_discord_user(@player1, show_room_path)

    assert_selector ".roaming-avatar[aria-label='Alice']", wait: 5
    assert_selector ".roaming-avatar[aria-label='Bob']", wait: 5
  end

  test "new avatars auto-show name tooltips" do
    visit_as_discord_user(@player1, show_room_path)

    # New avatars auto-show their name tooltip for 15 seconds
    assert_selector ".roaming-avatar-tooltip", text: "Alice", wait: 5
    assert_selector ".roaming-avatar-tooltip", text: "Bob", wait: 5
  end

  test "status badges are hidden during WaitingRoom phase" do
    visit_as_discord_user(@player1, show_room_path)

    assert_selector ".roaming-avatar", minimum: 1, wait: 5
    assert_no_selector ".roaming-avatar-status"
  end

  test "a late previous-round completion does not show a checkmark" do
    visit_as_discord_user(@player1, show_room_path)
    assert_selector ".roaming-avatar[aria-label='Bob']", wait: 5

    set_phase("Answering")
    set_status(@player2, "Voted") # late broadcast from the previous round
    within_avatar("Bob") do
      assert_selector ".roaming-avatar-status--pending", visible: :all
      assert_no_selector ".roaming-avatar-status--done", visible: :all
    end

    set_status(@player2, "Answered")
    within_avatar("Bob") { assert_selector ".roaming-avatar-status--done", visible: :all }

    # Entering Voting keeps the answer checkmark from carrying over.
    set_phase("Voting")
    within_avatar("Bob") do
      assert_selector ".roaming-avatar-status--pending", visible: :all
      assert_no_selector ".roaming-avatar-status--done", visible: :all
    end
  end

  test "celebrations stop when the room leaves FinalResults" do
    visit_as_discord_user(@player1, show_room_path)
    assert_selector ".roaming-avatar[aria-label='Bob']", wait: 5
    # Animations disabled: in-flight effects would never clean themselves up.
    page.execute_script("const s = document.createElement('style'); s.textContent = '* { animation: none !important; }'; document.head.appendChild(s)")

    set_phase("FinalResults")
    page.execute_script(<<~JS)
      const controller = window.Stimulus.getControllerForElementAndIdentifier(document.getElementById("roaming-avatars"), "roaming-avatars")
      const bob = document.querySelector(".roaming-avatar[aria-label='Bob']")
      controller.spawnFirework({ el: bob, h: 40 })
      const spark = document.createElement("div")
      spark.className = "roaming-avatar-spark"
      bob.appendChild(spark)
    JS
    assert_selector ".roaming-avatar-rocket", visible: :all
    assert_selector ".roaming-avatar-spark", visible: :all

    set_phase("Credits")
    assert_no_selector ".roaming-avatar-rocket, .roaming-avatar-burst, .roaming-avatar-spark", visible: :all
    assert page.evaluate_script(<<~JS), "firework timer still scheduled after leaving FinalResults"
      window.Stimulus.getControllerForElementAndIdentifier(document.getElementById("roaming-avatars"), "roaming-avatars").fireworkTimer == null
    JS
  end

  test "round awards do not carry into the credits" do
    visit_as_discord_user(@player1, show_room_path)
    assert_selector ".roaming-avatar[aria-label='Bob']", wait: 5

    set_phase("Results")
    page.execute_script("document.getElementById('waiting_room_user_#{@player2.id}').dataset.accolade = 'winner podium_1st'")
    within_avatar("Bob") do
      assert_selector ".roaming-avatar-crown", visible: :all
      assert_no_selector ".roaming-avatar-trophy", visible: :all
    end

    set_phase("Credits")
    within_avatar("Bob") do
      assert_no_selector ".roaming-avatar-crown", visible: :all
      assert_selector ".roaming-avatar-trophy", visible: :all
    end
  end

  private

  # Set a plain cookie to simulate Discord auth, then visit the target page.
  # Must visit a page on the domain first so the cookie is scoped correctly.
  def visit_as_discord_user(user, path)
    visit new_session_path
    page.execute_script("document.cookie = 'discord_test_user_id=#{user.id}; path=/'")
    page.execute_script("window.location.href = '#{path}'")
    assert_text "Welcome", wait: 5
  end

  def set_phase(phase)
    page.execute_script("document.getElementById('roaming-avatars').dataset.roamingAvatarsPhaseValue = '#{phase}'")
  end

  def set_status(user, status)
    page.execute_script("document.getElementById('waiting_room_user_#{user.id}').dataset.status = '#{status}'")
  end

  def within_avatar(name, &block)
    within(find(".roaming-avatar[aria-label='#{name}']", visible: :all), &block)
  end
end
