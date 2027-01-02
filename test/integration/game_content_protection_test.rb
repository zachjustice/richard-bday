require "test_helper"

# Regression coverage for issue #74: editor deletes must not remove content a
# game depends on. Deleting a prompt, blank or story that a game uses is
# refused and the editor is told why, so a live game keeps every round and
# a finished game keeps its final story.
class GameContentProtectionTest < ActionDispatch::IntegrationTest
  setup do
    @editor = editors(:one)
    suffix = SecureRandom.hex(4)

    @story = Story.create!(
      title: "Protected #{suffix}", original_text: "x", text: "placeholder",
      published: true, author: @editor
    )
    @blanks = 3.times.map { |i| Blank.create!(story: @story, tags: "tag#{i}-#{suffix}") }
    @story.update!(text: @blanks.map(&:placeholder_text).join(" and "))
    @prompts = @blanks.each_with_index.map do |blank, i|
      prompt = Prompt.create!(description: "Protected prompt #{i} #{suffix}", tags: blank.tags, creator: @editor)
      StoryPrompt.create!(story: @story, blank: blank, prompt: prompt)
      prompt
    end

    @room = Room.create!(code: "gp#{suffix}", status: RoomStatus::WaitingRoom)
    @creator = User.create!(name: "Creator-gp#{suffix}", room: @room, role: User::CREATOR)
    @player = User.create!(name: "PlayerGP#{suffix}", room: @room, role: User::PLAYER)

    resume_session_as(@room.code, @creator.name)
    post initialize_room_path(@room)
    post start_room_path(@room), params: { story: @story.id }
    @room.reload
    assert_equal RoomStatus::Answering, @room.status
    @game = @room.current_game

    sign_in_as_editor(@editor)
  end

  test "deleting a future prompt of a live game is refused and the game keeps every round" do
    future = GamePrompt.where(game: @game).order(:order).last

    assert_no_difference([ "Prompt.count", "GamePrompt.count", "StoryPrompt.count" ]) do
      delete destroy_prompt_path(future.prompt), as: :turbo_stream
    end
    assert_response :unprocessable_entity
    assert_match(/can&#39;t be deleted because it has been used in a game/, response.body)
    assert_no_match(/turbo-stream action="remove"/, response.body)

    assert_no_difference("Prompt.count") do
      delete destroy_prompt_path(future.prompt)
    end
    assert_redirected_to prompts_index_path
    assert_match(/used in a game/, flash[:alert])

    # The host still plays all three rounds before reaching the story.
    rounds_played = 1
    loop do
      @room.reload.update!(status: RoomStatus::Results)
      post next_room_path(@room), params: { game_prompt_id: @game.reload.current_game_prompt_id }
      break if @room.reload.status == RoomStatus::FinalResults

      rounds_played += 1
    end
    assert_equal 3, rounds_played
    assert_equal future.id, @game.reload.current_game_prompt_id
  end

  test "deleting a blank used by a game is refused" do
    blank = GamePrompt.where(game: @game).order(:order).last.blank

    assert_no_difference([ "Blank.count", "GamePrompt.count" ]) do
      delete story_blank_path(@story, blank), as: :turbo_stream
    end
    assert_response :unprocessable_entity
    assert_match(/blank can&#39;t be deleted/, response.body)

    assert_no_difference("Blank.count") do
      delete story_blank_path(@story, blank)
    end
    assert_redirected_to edit_story_path(@story)
    assert_match(/used in a game/, flash[:alert])
  end

  test "deleting a played story is refused and keeps its blanks and prompts" do
    assert_no_difference([ "Story.count", "Blank.count", "StoryPrompt.count", "GamePrompt.count" ]) do
      delete story_path(@story)
    end
    assert_redirected_to story_path(@story)
    assert_match(/played in a game/, flash[:alert])
  end

  test "a finished game's final story keeps its prompts" do
    @room.update!(status: RoomStatus::FinalResults)

    @prompts.each do |prompt|
      assert_no_difference("Prompt.count") { delete destroy_prompt_path(prompt) }
    end
    assert_equal 3, GamePrompt.where(game: @game).count
  end

  test "a prompt no game has used can still be deleted" do
    unused = Prompt.create!(description: "Unused #{SecureRandom.hex(4)}", tags: "x", creator: @editor)
    StoryPrompt.create!(story: @story, blank: @blanks.first, prompt: unused)

    assert_difference([ "Prompt.count", "StoryPrompt.count" ], -1) do
      delete destroy_prompt_path(unused), as: :turbo_stream
    end
    assert_response :success
  end

  test "advancing skips a gap in round order instead of ending the game" do
    rounds = GamePrompt.where(game: @game).order(:order).to_a
    rounds.last.update_column(:order, rounds.last.order + 5)

    @room.update!(status: RoomStatus::Results)
    post next_room_path(@room), params: { game_prompt_id: rounds.first.id }
    assert_equal rounds.second.id, @game.reload.current_game_prompt_id

    @room.reload.update!(status: RoomStatus::Results)
    post next_room_path(@room), params: { game_prompt_id: rounds.second.id }
    assert_equal RoomStatus::Answering, @room.reload.status
    assert_equal rounds.last.id, @game.reload.current_game_prompt_id
  end
end
