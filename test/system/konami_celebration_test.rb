require "application_system_test_case"

class KonamiCelebrationTest < ApplicationSystemTestCase
  SEQUENCE = %i[up up down down left right left right].freeze

  test "repeated triggers show one overlay and dismissal allows a later celebration" do
    visit root_path
    wait_for_page_ready(controller: "konami")

    enter_code
    enter_code
    assert_selector ".konami-overlay", count: 1

    find(".konami-overlay").click
    assert_no_selector ".konami-overlay"
    assert_equal 0, page.evaluate_script("document.querySelectorAll('.konami-canvas').length")

    enter_code
    assert_selector ".konami-overlay", count: 1
  end

  test "navigating away removes the celebration and the next page can show it again" do
    visit root_path
    wait_for_page_ready(controller: "konami")

    enter_code
    assert_selector ".konami-overlay", count: 1

    # The overlay covers the page, so follow the link through Turbo directly.
    page.execute_script("Turbo.visit('#{about_path}')")
    assert_current_path about_path
    assert_no_selector ".konami-overlay"

    enter_code
    assert_selector ".konami-overlay", count: 1
  end

  private

  def enter_code
    find("body").send_keys(*SEQUENCE, "b", "a")
  end
end
