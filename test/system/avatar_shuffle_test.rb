require "application_system_test_case"

class AvatarShuffleTest < ApplicationSystemTestCase
  test "shuffle suspends selection until the displayed avatar settles" do
    visit new_session_path
    fill_in "name", with: "Ari"
    fill_in "code", with: rooms(:one).code
    click_button "Join Game"
    assert_selector "#avatar-picker button:disabled", text: /selected/i

    picker = find("#avatar-picker")
    current = picker["data-avatar-carousel-current-value"]
    other = (User::AVATARS - User.where(room: rooms(:one)).pluck(:avatar)).first

    # Constrain the draw to exercise both outcomes without relying on random luck.
    [ [ other, "Submit" ], [ current, "Selected" ] ].each do |avatar, label|
      state = page.evaluate_script(<<~JS)
        (() => {
          const picker = document.querySelector("#avatar-picker")
          const avatars = JSON.parse(picker.dataset.avatarCarouselAvatarsValue)
          picker.dataset.avatarCarouselTakenValue = JSON.stringify(avatars.filter(a => a !== #{avatar.to_json}))
          let submitted = false
          picker.querySelector("form").addEventListener("submit", event => {
            submitted = true
            event.preventDefault()
          }, { once: true })
          picker.querySelector('[data-action="avatar-carousel#shuffle"]').click()
          picker.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter" }))
          const submit = picker.querySelector('button[type="submit"]')
          return [submit.textContent.trim(), submit.disabled, submitted]
        })()
      JS
      assert_equal [ "Shuffling…", true, false ], state
      assert_selector "#avatar-picker button[type='submit']", text: /#{label}/i
      assert_equal avatar, find("#avatar-picker .avatar-emoji").text
      assert_equal avatar, find("#avatar-picker input[name='avatar']", visible: :all).value
      assert_equal label == "Selected", find("#avatar-picker button[type='submit']").disabled?
    end
  end

  test "shuffle onto an avatar reserved since the picker loaded refreshes choices" do
    visit new_session_path
    fill_in "name", with: "Bea"
    fill_in "code", with: rooms(:one).code
    click_button "Join Game"
    assert_selector "#avatar-picker button:disabled", text: /selected/i

    user = User.find_by!(name: "Bea", room: rooms(:one))
    original = user.avatar
    contested = (User::AVATARS - User.where(room: rooms(:one)).pluck(:avatar)).first
    # A rival claims the avatar after this picker rendered its availability.
    User.create!(name: "Rival", room: rooms(:one), role: User::PLAYER, avatar: contested)

    # Force the stale shuffle to land on the contested avatar.
    page.execute_script(<<~JS)
      const picker = document.querySelector("#avatar-picker")
      const avatars = JSON.parse(picker.dataset.avatarCarouselAvatarsValue)
      picker.dataset.avatarCarouselTakenValue = JSON.stringify(avatars.filter(a => a !== #{contested.to_json}))
      picker.querySelector('[data-action="avatar-carousel#shuffle"]').click()
    JS
    assert_selector "#avatar-picker button[type='submit']:not(:disabled)", text: /submit/i
    assert_equal contested, find("#avatar-picker .avatar-emoji").text
    click_button "Submit"

    assert_selector "#avatar-picker [role='alert']", text: /just taken/i
    assert_selector "#avatar-picker button[type='submit']:disabled", text: /taken/i
    picker = find("#avatar-picker")
    assert_includes JSON.parse(picker["data-avatar-carousel-taken-value"]), contested
    assert_equal original, picker["data-avatar-carousel-current-value"]
    assert_equal original, user.reload.avatar
    assert_equal 1, User.where(room: rooms(:one), avatar: contested).count
  end
end
