require "test_helper"

class StoryPromptTest < ActiveSupport::TestCase
  test "links a prompt to a blank of the same story" do
    story_prompt = StoryPrompt.new(story: stories(:one), blank: blanks(:one), prompt: prompts(:three))
    assert story_prompt.valid?
  end

  test "rejects a blank from a different story" do
    story_prompt = StoryPrompt.new(story: stories(:one), blank: blanks(:three), prompt: prompts(:one))

    assert_not story_prompt.valid?
    assert_includes story_prompt.errors[:blank], "does not belong to this story"
  end
end
