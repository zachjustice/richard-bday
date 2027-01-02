require "test_helper"
require_relative "../../db/migrate/20261231000002_correct_shakespeare_story_copy"

class CorrectShakespeareStoryCopyTest < ActiveSupport::TestCase
  test "corrects existing story and linked prompts without changing blank IDs or other stories" do
    story = stories(:one)
    story.update_columns(title: "Short Excerpt from an Essay on a Shakespearen play", text: "{12} in real life.' They write about {42}.")
    stories(:two).update_columns(text: story.text)
    prompts(:one).update_columns(description: "What is a made-up title of an academic essay about sex that was required reading in your high school english class?")
    prompts(:two).update_columns(description: "Historians have located a long-lost Shakespearean play. Surprisingly, its named: _____.")

    ActiveRecord::Migration.suppress_messages { CorrectShakespeareStoryCopy.new.migrate(:up) }

    assert_equal "Short Excerpt from an Essay on a Shakespearean play", story.reload.title
    assert_equal "{12} in real life. They write about {42}.", story.text
    assert_includes prompts(:one).reload.description, "high school English class?"
    assert_includes prompts(:two).reload.description, "it's named"
    assert_equal "{12} in real life.' They write about {42}.", stories(:two).reload.text
  end
end
