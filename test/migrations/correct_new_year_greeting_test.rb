require "test_helper"
require_relative "../../db/migrate/20261231000003_correct_new_year_greeting"

class CorrectNewYearGreetingTest < ActiveSupport::TestCase
  test "corrects the greeting in both versions and preserves blanks and unrelated stories" do
    story = stories(:one)
    story.update_columns(title: "Happy New Years! The Story of 2026", text: "{42}. Happy New Years Everyone!",
      original_text: "Original. Happy New Years Everyone!")
    stories(:two).update_columns(text: story.text)

    ActiveRecord::Migration.suppress_messages { CorrectNewYearGreeting.new.migrate(:up) }

    assert_equal "Happy New Year! The Story of 2026", story.reload.title
    assert_equal "{42}. Happy New Year, everyone!", story.text
    assert_equal "Original. Happy New Year, everyone!", story.original_text
    assert_equal "{42}. Happy New Years Everyone!", stories(:two).reload.text
  end

  test "skips the rename if another story already has the corrected title" do
    stories(:one).update_columns(title: "Happy New Years! The Story of 2026")
    stories(:two).update_columns(title: "Happy New Year! The Story of 2026")

    ActiveRecord::Migration.suppress_messages { CorrectNewYearGreeting.new.migrate(:up) }

    assert_equal "Happy New Years! The Story of 2026", stories(:one).reload.title
  end
end
