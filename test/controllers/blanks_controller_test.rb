require "test_helper"

class BlanksControllerTest < ActionDispatch::IntegrationTest
  setup do
    @editor = editors(:one)
    @editor_session = editor_sessions(:one)
    @story = stories(:one)
    @blank = blanks(:one)
    @prompt = prompts(:one)
  end

  test "requires editor authentication" do
    post story_blanks_path(@story), params: {
      blank: { tags: "noun", new_prompts: [ { description: "Name something" } ] }
    }
    assert_redirected_to editor_login_path
  end

  test "create with valid params returns turbo stream and closes modal" do
    sign_in_as_editor(@editor_session)

    assert_difference("Blank.count", 1) do
      post story_blanks_path(@story), params: {
        blank: {
          tags: "animal,noun",
          new_prompts: [ { description: "Name a pet" } ]
        }
      }, as: :turbo_stream
    end

    assert_response :success
  end

  test "create with missing tags re-renders with error" do
    sign_in_as_editor(@editor_session)

    assert_no_difference("Blank.count") do
      post story_blanks_path(@story), params: {
        blank: {
          tags: "",
          new_prompts: [ { description: "Name a pet" } ]
        }
      }, as: :turbo_stream
    end

    assert_response :success
    assert_match(/blank-modal-form/, response.body)
  end

  test "create with no prompts re-renders with error" do
    sign_in_as_editor(@editor_session)

    assert_no_difference("Blank.count") do
      post story_blanks_path(@story), params: {
        blank: {
          tags: "noun"
        }
      }, as: :turbo_stream
    end

    assert_response :success
    assert_match(/blank-modal-form/, response.body)
  end

  test "edit renders turbo stream with blank data" do
    sign_in_as_editor(@editor_session)

    get edit_story_blank_path(@story, @blank), as: :turbo_stream

    assert_response :success
    assert_match(/blank-modal-form/, response.body)
  end

  test "update with valid params replaces blank partial" do
    sign_in_as_editor(@editor_session)

    patch story_blank_path(@story, @blank), params: {
      blank: {
        tags: "adjective",
        existing_prompt_ids: [ @prompt.id.to_s ]
      }
    }, as: :turbo_stream

    assert_response :success
    @blank.reload
    assert_equal "adjective", @blank.tags
  end

  test "update with invalid params re-renders form and preserves original tags" do
    sign_in_as_editor(@editor_session)
    original_tags = @blank.tags

    patch story_blank_path(@story, @blank), params: {
      blank: {
        tags: "",
        existing_prompt_ids: [ @prompt.id.to_s ]
      }
    }, as: :turbo_stream

    assert_response :success
    assert_match(/blank-modal-form/, response.body)
    assert_equal original_tags, @blank.reload.tags
  end

  test "failed create keeps the submitted prompt choices for a retry" do
    sign_in_as_editor(@editor_session)
    missing_id = Prompt.maximum(:id).to_i + 1000

    assert_no_difference("Blank.count") do
      post story_blanks_path(@story), params: {
        blank: {
          tags: "animal",
          existing_prompt_ids: [ @prompt.id.to_s, missing_id.to_s ],
          new_prompts: [ { description: "Name a <loud> pet" } ]
        }
      }, as: :turbo_stream
    end

    assert_response :success
    assert_includes response.body, "not found: #{missing_id}"
    assert_includes response.body, %(name="blank[existing_prompt_ids][]" value="#{@prompt.id}")
    assert_includes response.body, %(name="blank[existing_prompt_ids][]" value="#{missing_id}")
    assert_includes response.body, ERB::Util.html_escape([ @prompt.id.to_s, missing_id.to_s ].to_json)
    assert_includes response.body, "Name a &lt;loud&gt; pet</textarea>"
  end

  test "failed update keeps the submitted selection instead of the saved one" do
    sign_in_as_editor(@editor_session)
    other = prompts(:two)

    patch story_blank_path(@story, @blank), params: {
      blank: { tags: "", existing_prompt_ids: [ other.id.to_s ] }
    }, as: :turbo_stream

    assert_response :success
    assert_includes response.body, %(name="blank[existing_prompt_ids][]" value="#{other.id}")
    assert_not_includes response.body, %(name="blank[existing_prompt_ids][]" value="#{@prompt.id}")
    assert_equal [ @prompt.id ], @blank.reload.prompts.pluck(:id)
  end

  test "edit form submits the saved prompts even before they are shown" do
    sign_in_as_editor(@editor_session)

    get edit_story_blank_path(@story, @blank), as: :turbo_stream

    assert_response :success
    assert_includes response.body, %(name="blank[existing_prompt_ids][]" value="#{@prompt.id}")
  end

  test "destroy removes blank via turbo stream" do
    sign_in_as_editor(@editor_session)
    blank = Blank.create!(tags: "test", story: @story)

    assert_difference("Blank.count", -1) do
      delete story_blank_path(@story, blank), as: :turbo_stream
    end

    assert_response :success
  end
end
