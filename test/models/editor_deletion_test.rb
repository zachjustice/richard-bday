require "test_helper"

class EditorDeletionTest < ActiveSupport::TestCase
  test "deleting an editor who owns prompts is refused and changes nothing" do
    editor = editors(:one)
    story = Story.create!(title: "Owned by one", original_text: "x", text: "y", author: editor)
    invitation, _token = EditorInvitation.create_with_token(email: "accepted@example.com")
    invitation.mark_accepted!(editor)
    prompt_ids = editor.prompts.pluck(:id)
    assert prompt_ids.any?

    assert_no_difference [ "Editor.count", "Prompt.count", "EditorSession.count" ] do
      assert_not editor.destroy
    end

    assert_includes editor.errors.full_messages.join, "prompts"
    assert Editor.exists?(editor.id)
    assert_equal prompt_ids.sort, Prompt.where(creator_id: editor.id).pluck(:id).sort
    assert_equal editor.id, story.reload.author_id
    assert_equal editor.id, invitation.reload.editor_id
  end

  test "destroy! on an editor who owns prompts raises a record-not-destroyed error" do
    assert_raises(ActiveRecord::RecordNotDestroyed) { editors(:one).destroy! }
  end

  test "deleting an editor without prompts keeps their stories and accepted invitation" do
    editor = Editor.create!(username: "no_prompts", email: "noprompts@example.com", password: "password123")
    story = Story.create!(title: "Orphan-to-be", original_text: "x", text: "y", author: editor)
    invitation, _token = EditorInvitation.create_with_token(email: "noprompts@example.com")
    invitation.mark_accepted!(editor)
    editor.editor_sessions.create!(user_agent: "test", ip_address: "127.0.0.1")

    assert editor.destroy

    assert_not Editor.exists?(editor.id)
    assert_nil story.reload.author_id
    invitation.reload
    assert invitation.accepted?
    assert_nil invitation.editor_id
    assert_empty EditorSession.where(editor_id: editor.id)
  end
end
