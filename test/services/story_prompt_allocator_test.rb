require "test_helper"

class StoryPromptAllocatorTest < ActiveSupport::TestCase
  setup do
    @story = Story.create!(title: "Alloc #{SecureRandom.hex(4)}", text: "draft", original_text: "draft")
    @blank_a = Blank.create!(story: @story, tags: "noun")
    @blank_b = Blank.create!(story: @story, tags: "noun")
    @shared = prompt("Shared")
    @only_a = prompt("Only A")
  end

  test "overlapping choices still give every blank a distinct prompt" do
    # Blank B can only use the shared prompt, so a greedy pick that gives
    # it to blank A would strand blank B.
    link(@blank_a, @shared, @only_a)
    link(@blank_b, @shared)

    50.times do |seed|
      allocation = StoryPromptAllocator.new(@story, random: Random.new(seed)).call

      assert_equal({ @blank_a.id => @only_a.id, @blank_b.id => @shared.id }, allocation, "seed #{seed}")
    end
  end

  test "returns nil when blanks only share a single prompt" do
    link(@blank_a, @shared)
    link(@blank_b, @shared)

    assert_nil StoryPromptAllocator.new(@story).call
    assert_equal [ @blank_b.id ], StoryPromptAllocator.new(@story).unallocatable_blank_ids
  end

  test "returns nil when a blank has no prompt choices" do
    link(@blank_a, @shared)

    assert_nil StoryPromptAllocator.new(@story).call
  end

  test "returns nil for a story without blanks" do
    @story.blanks.destroy_all

    assert_nil StoryPromptAllocator.new(@story).call
  end

  test "ignores prompt links that belong to another story's blank" do
    other = Story.create!(title: "Other #{SecureRandom.hex(4)}", text: "x", original_text: "x")
    StoryPrompt.create!(story: other, blank: @blank_b, prompt: @only_a)
    link(@blank_a, @shared)

    assert_nil StoryPromptAllocator.new(@story).call
  end

  private

  def prompt(description)
    Prompt.create!(description: "#{description} #{SecureRandom.hex(4)}", tags: "noun", creator: editors(:one))
  end

  def link(blank, *prompts)
    prompts.each { |p| StoryPrompt.create!(story: @story, blank: blank, prompt: p) }
  end
end
