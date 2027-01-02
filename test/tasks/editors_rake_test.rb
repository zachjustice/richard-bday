require "test_helper"
require "rake"
require "minitest/mock"

class EditorsRakeTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("editors:delete")
  end

  def run_task(name, *args)
    task = Rake::Task[name]
    task.reenable
    status = 0
    out, _err = capture_io do
      task.invoke(*args)
    rescue SystemExit => e
      status = e.status
    end
    [ out, status ]
  end

  test "editors:delete refuses an editor who owns prompts with a clear message" do
    out, status = run_task("editors:delete", "editor_one")

    assert_equal 1, status
    assert_match "Editor 'editor_one' was not deleted", out
    assert_match "still own 2 prompts", out
    assert Editor.exists?(username: "editor_one")
  end

  test "editors:delete removes an editor without prompts" do
    Editor.create!(username: "deletable", email: "deletable@example.com", password: "password123")

    out, status = run_task("editors:delete", "deletable")

    assert_equal 0, status
    assert_match "Editor 'deletable' deleted", out
    assert_not Editor.exists?(username: "deletable")
  end

  test "editors:delete reports an unknown editor" do
    out, status = run_task("editors:delete", "nobody")

    assert_equal 1, status
    assert_match "not found", out
  end

  test "editors:invite sends an invitation" do
    out = nil
    assert_emails 1 do
      out, status = run_task("editors:invite", "invitee@example.com")
      assert_equal 0, status
    end

    assert_match "Invitation sent to invitee@example.com", out
    assert_equal 1, EditorInvitation.pending.where(email: "invitee@example.com").count
  end

  test "editors:invite ignores an unexpired superseded invitation" do
    superseded, = EditorInvitation.create_with_token(email: "invitee@example.com", state: "superseded")

    out = nil
    $stdin.stub(:gets, nil) do
      assert_emails 1 do
        out, status = run_task("editors:invite", "invitee@example.com")
        assert_equal 0, status
      end
    end

    assert_match "Invitation sent to invitee@example.com", out
    assert_no_match(/pending invitation already exists|Earlier pending invitations/, out)
    assert_equal "superseded", superseded.reload.state
    assert_equal 1, EditorInvitation.pending.where(email: "invitee@example.com").count
  end

  test "editors:invite reports failed delivery and keeps no pending invitation" do
    delivery = Object.new
    def delivery.deliver_now = raise(Net::SMTPFatalError.new("550 mailbox unavailable"))

    out = status = nil
    EditorMailer.stub(:invitation, ->(*) { delivery }) do
      out, status = run_task("editors:invite", "invitee@example.com")
    end

    assert_equal 1, status
    assert_match "Failed to send invitation", out
    assert_match "No new invitation was saved", out
    assert_empty EditorInvitation.where(email: "invitee@example.com")
  end
end
