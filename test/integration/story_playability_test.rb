require "minitest/mock"
require "test_helper"

# Regression coverage for issue #65: incomplete drafts stay editable, but a
# story with empty or mismatched blanks or missing prompt choices cannot be
# published or started, and a failed start leaves no partial game behind.
class StoryPlayabilityTest < ActionDispatch::IntegrationTest
  setup do
    @editor = editors(:one)
    suffix = SecureRandom.hex(4)
    @story = Story.create!(title: "Playability #{suffix}", text: "draft", original_text: "draft", author: @editor)
    @blank_a = Blank.create!(story: @story, tags: "noun")
    @blank_b = Blank.create!(story: @story, tags: "noun")
    @shared = make_prompt("Shared #{suffix}")
    @only_a = make_prompt("Only A #{suffix}")
    StoryPrompt.create!(story: @story, blank: @blank_a, prompt: @shared)
    StoryPrompt.create!(story: @story, blank: @blank_a, prompt: @only_a)
    StoryPrompt.create!(story: @story, blank: @blank_b, prompt: @shared)
    @valid_text = "The {#{@blank_a.id}} met the {#{@blank_b.id}}."
  end

  #################################################
  # Publication
  #################################################

  test "incomplete drafts remain editable" do
    sign_in_as_editor(@editor)

    patch story_path(@story), params: { story: { text: "The {#{@blank_a.id}} and {123456}." } }

    assert_redirected_to edit_story_path(@story)
    assert_equal "The {#{@blank_a.id}} and {123456}.", @story.reload.text
    assert_not @story.published?
  end

  test "publishing with mismatched blanks is rejected" do
    sign_in_as_editor(@editor)

    patch story_path(@story), params: { story: { text: "Only {#{@blank_a.id}} here.", published: "1", genre_ids: [ genres(:comedy).id ] } }

    assert_response :unprocessable_entity
    assert_includes response.body, "Blanks missing from the text: {#{@blank_b.id}}"
    @story.reload
    assert_not @story.published?
    assert_equal "draft", @story.text
    assert_empty @story.genres, "a rejected publish must not save genre changes"
  end

  test "publishing with a blank that has no prompt choices is rejected" do
    StoryPrompt.where(blank: @blank_b).destroy_all
    sign_in_as_editor(@editor)

    patch story_path(@story), params: { story: { text: @valid_text, published: "1" } }

    assert_response :unprocessable_entity
    assert_includes response.body, "Blanks without prompt choices: {#{@blank_b.id}}"
    assert_not @story.reload.published?
  end

  test "publishing a story without blanks is rejected, including on create" do
    sign_in_as_editor(@editor)

    assert_no_difference("Story.count") do
      post stories_path, params: { story: { title: "Empty #{SecureRandom.hex(4)}", original_text: "x", text: "No blanks.", published: "1" } }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Story has no blanks"
  end

  test "publishing a playable story with overlapping prompt choices succeeds" do
    sign_in_as_editor(@editor)

    patch story_path(@story), params: { story: { text: @valid_text, published: "1" } }

    assert_redirected_to edit_story_path(@story)
    assert @story.reload.published?
  end

  test "a published story's text cannot be edited into a mismatch" do
    @story.update!(text: @valid_text, published: true)
    sign_in_as_editor(@editor)

    patch story_path(@story), params: { story: { text: "Only {#{@blank_a.id}} now." } }

    assert_response :unprocessable_entity
    assert_equal @valid_text, @story.reload.text
  end

  #################################################
  # Start
  #################################################

  test "start gives overlapping blanks distinct prompts" do
    @story.update!(text: @valid_text, published: true)
    room = join_story_selection_room

    post start_room_path(room), params: { story: @story.id }

    assert_equal RoomStatus::Answering, room.reload.status
    prompts = GamePrompt.where(game: room.current_game).order(:order).pluck(:blank_id, :prompt_id)
    assert_equal [ [ @blank_a.id, @only_a.id ], [ @blank_b.id, @shared.id ] ], prompts
  end

  test "start rejects a published story whose blanks no longer match" do
    @story.update!(text: @valid_text, published: true)
    Blank.create!(story: @story, tags: "noun") # added after publication, not in the text
    assert_start_rejected(/Blanks missing from the text/)
  end

  test "start rejects a published story with a blank missing prompt choices" do
    @story.update!(text: @valid_text, published: true)
    StoryPrompt.where(blank: @blank_a).destroy_all
    assert_start_rejected(/Blanks without prompt choices/)
  end

  test "start rejects a story with no blanks" do
    empty = Story.create!(title: "No blanks #{SecureRandom.hex(4)}", text: "x", original_text: "x", published: true)
    assert_start_rejected(/Story has no blanks/, story: empty)
  end

  test "start rejects unpublished drafts" do
    @story.update!(text: @valid_text)
    assert_start_rejected(/not published/)
  end

  test "start rolls back the game when prompt allocation fails" do
    @story.update!(text: @valid_text, published: true)
    # Validation passes, but allocation then comes back empty (for example,
    # prompt links changed between the check and the allocation).
    allocator = Struct.new(:calls) do
      def unallocatable_blank_ids = []
      def call
        self.calls += 1
        nil
      end
    end.new(0)

    StoryPromptAllocator.stub(:new, ->(*) { allocator }) do
      assert_start_rejected(/not enough distinct prompt choices/)
    end
    assert_equal 1, allocator.calls
  end

  test "start rolls back earlier game prompts when a later one fails to save" do
    @story.update!(text: @valid_text, published: true)
    original_create = GamePrompt.method(:create!)
    calls = 0
    failing_create = lambda do |**attrs|
      calls += 1
      raise ActiveRecord::RecordInvalid, GamePrompt.new if calls == 2
      original_create.call(**attrs)
    end

    GamePrompt.stub(:create!, failing_create) do
      assert_start_rejected(/Couldn't start game/)
    end
    assert_equal 2, calls
  end

  private

  def make_prompt(description)
    Prompt.create!(description: description, tags: "noun", creator: @editor)
  end

  def join_story_selection_room
    suffix = SecureRandom.hex(4)
    room = Room.create!(code: "sp#{suffix}", status: RoomStatus::StorySelection, voting_style: "vote_once")
    creator = User.create!(name: "Creator-sp#{suffix}", room: room, role: User::CREATOR)
    User.create!(name: "PlayerSP#{suffix}", room: room, role: User::PLAYER)
    resume_session_as(room.code, creator.name)
    room
  end

  def assert_start_rejected(message, story: @story)
    room = join_story_selection_room

    assert_no_difference([ "Game.count", "GamePrompt.count" ]) do
      post start_room_path(room), params: { story: story.id, room: { voting_style: "ranked_top_3" } }
    end

    assert_redirected_to room_status_path(room)
    assert_match(/Couldn't start game/, flash[:alert])
    assert_match(message, flash[:alert])
    room.reload
    assert_equal RoomStatus::StorySelection, room.status
    assert_nil room.current_game_id
    assert_equal "vote_once", room.voting_style
  end
end
