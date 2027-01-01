require "test_helper"

class StoriesHelperTest < ActionView::TestCase
  test "speech, host and export share one period at an answer boundary" do
    text = "They {12}. Then {34}."
    answers = { "{12}" => [ "cut prices.", 1 ], "{34}" => [ "left", 2 ] }
    expected = "They cut prices. Then left."

    assert_equal expected, render_plaintext(text, answers)
    assert_equal expected, strip_tags(render_story_with_tooltips(text, answers))
    assert_equal expected, strip_tags(render_story_with_bold_underline(text, answers))
    assert_equal "cut prices.", answers["{12}"].first
  end

  test "keeps punctuation in other contexts and preserves authored ellipses" do
    answers = { "{1}" => [ "Dr.", 1 ], "{2}" => [ "wait", 2 ] }
    assert_equal "Dr. Jones said wait...", render_plaintext("{1} Jones said {2}...", answers)
    assert_equal "wait...", render_plaintext("{2}.", { "{2}" => [ "wait...", 2 ] })
  end

  test "a blank without a winning answer renders without a tooltip" do
    html = render_story_with_tooltips("A {1} and a {2}.", { "{1}" => [ "cat", 7 ] })

    assert_includes html, game_prompt_tooltip_path(7)
    assert_equal "A cat and a .", strip_tags(html)
  end
end
