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
end
