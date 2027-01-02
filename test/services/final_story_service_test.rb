require "test_helper"

class FinalStoryServiceTest < ActiveSupport::TestCase
  # Scenario text is set directly after game creation to exercise final story
  # rendering; editor changes to played stories have separate request coverage.
  def setup
    suffix = SecureRandom.hex(4)

    Turbo::StreamsChannel.define_singleton_method(:broadcast_replace_to) { |*| }
    Turbo::StreamsChannel.define_singleton_method(:broadcast_action_to) { |*| }

    @room = Room.create!(code: "fs#{suffix}", status: RoomStatus::FinalResults, voting_style: "vote_once")
    @story = Story.create!(title: "FS #{suffix}", text: "placeholder", original_text: "original", published: true)
    @blank1 = Blank.create!(story: @story, tags: "noun")
    @blank2 = Blank.create!(story: @story, tags: "adj")

    @story.update!(text: "The {#{@blank1.id}} was {#{@blank2.id}}.")
    @game = Game.create!(story: @story, room: @room)

    @editor = Editor.create!(username: "fs#{suffix}", email: "fs#{suffix}@test.com", password: "password123", password_confirmation: "password123")
    @prompt1 = Prompt.create!(description: "FS prompt1 #{suffix}", tags: "noun", creator: @editor)
    @prompt2 = Prompt.create!(description: "FS prompt2 #{suffix}", tags: "adj", creator: @editor)
    @gp1 = GamePrompt.create!(game: @game, prompt: @prompt1, blank: @blank1, order: 0)
    @gp2 = GamePrompt.create!(game: @game, prompt: @prompt2, blank: @blank2, order: 1)

    @room.update!(current_game: @game)
    @game.update!(current_game_prompt: @gp1)

    @player = User.create!(name: "FSP#{suffix}", room: @room, role: User::PLAYER)
  end

  test "maps winning answers to blank placeholders" do
    @story.update_column(:text, "The {#{@blank1.id}} was very {#{@blank2.id}}.")
    Answer.create!(game_prompt: @gp1, game: @game, user: @player, text: "cat", won: true)
    Answer.create!(game_prompt: @gp2, game: @game, user: @player, text: "fluffy", won: true)

    result = FinalStoryService.new(@game).call

    mapping = result[:blank_id_to_answer_text]
    assert_equal 2, mapping.size
    assert_equal "cat", mapping["{#{@blank1.id}}"].first
    assert_equal "fluffy", mapping["{#{@blank2.id}}"].first
  end

  test "uses smoothed_text when available" do
    @story.update_column(:text, "The {#{@blank1.id}} was great.")
    answer = Answer.create!(game_prompt: @gp1, game: @game, user: @player, text: "dog", won: true)
    answer.update!(smoothed_text: "adorable puppy")

    result = FinalStoryService.new(@game).call

    mapping = result[:blank_id_to_answer_text]
    assert_equal "adorable puppy", mapping["{#{@blank1.id}}"].first
  end

  test "selects a missing winner so the final story is complete" do
    dog = Answer.create!(game_prompt: @gp1, game: @game, user: @player, text: "dog", won: false)
    Answer.create!(game_prompt: @gp2, game: @game, user: @player, text: "fluffy", won: true)

    result = FinalStoryService.new(@game).call

    assert dog.reload.won?
    assert_equal [ "dog", @gp1.id ], result[:blank_id_to_answer_text]["{#{@blank1.id}}"]
    assert_equal [], result[:missing_blank_ids]
  end

  test "no answers for a round: fills the blank with the default answer" do
    User.create!(name: "Creator-#{@room.code}", room: @room, role: User::CREATOR)
    Answer.create!(game_prompt: @gp2, game: @game, user: @player, text: "fluffy", won: true)

    result = FinalStoryService.new(@game).call

    assert_equal Answer::DEFAULT_ANSWER, result[:blank_id_to_answer_text]["{#{@blank1.id}}"].first
    assert_equal 1, Answer.where(game_prompt: @gp1, won: true).count
  end

  test "flags blanks that still have no winner and fills them" do
    # No creator to own a default answer, and a blank with no round at all.
    orphan = Blank.create!(story: @story, tags: "verb")
    @story.update_column(:text, "The {#{@blank1.id}} can {#{orphan.id}}.")

    result = nil
    logged = capture_log { result = FinalStoryService.new(@game).call }

    assert_equal [ @blank1.id, orphan.id ], result[:missing_blank_ids]
    assert_equal [ Answer::DEFAULT_ANSWER, nil ], result[:blank_id_to_answer_text]["{#{orphan.id}}"]
    assert_equal [ Answer::DEFAULT_ANSWER, nil ], result[:blank_id_to_answer_text]["{#{@blank1.id}}"]
    assert_match(/Missing winners for blanks/, logged)
    assert_no_match(/LEFTOVER_REGEX/, logged)
  end

  test "does not select winners before the endgame" do
    @room.update!(status: RoomStatus::Answering)
    @story.update_column(:text, "The {#{@blank1.id}} was great.")
    dog = Answer.create!(game_prompt: @gp1, game: @game, user: @player, text: "dog", won: false)

    FinalStoryService.new(@game).call

    assert_not dog.reload.won?
  end

  test "returns original story text" do
    @story.update_column(:text, "The {#{@blank1.id}} was great.")

    result = FinalStoryService.new(@game).call

    assert_equal "The {#{@blank1.id}} was great.", result[:story_text]
  end

  private

  def capture_log
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = original
  end
end
