require "test_helper"

# Redeems one reset link from several threads, each with its own database
# connection, so the claim has to hold up outside a single test transaction.
class EditorPasswordResetConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @editor = Editor.create!(
      username: "concurrent_reset_#{SecureRandom.hex(4)}",
      email: "concurrent-reset-#{SecureRandom.hex(4)}@example.com",
      password: "password123"
    )
    @editor.editor_sessions.create!(user_agent: "Test", ip_address: "127.0.0.1")
  end

  teardown do
    @editor&.destroy
  end

  test "concurrent redemptions of one link succeed exactly once" do
    reset, _token = EditorPasswordReset.create_with_token(editor: @editor)
    passwords = %w[firstpassword1 secondpassword2 thirdpassword3]
    ready = Queue.new
    go = Queue.new

    threads = passwords.map do |password|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          copy = EditorPasswordReset.find(reset.id)
          ready << true
          go.pop
          [ password, copy.redeem(password) ]
        end
      end
    end
    passwords.size.times { ready.pop }
    passwords.size.times { go << true }
    results = threads.map(&:value)

    winners = results.select { |_password, result| result == :redeemed }
    assert_equal 1, winners.size, results.inspect
    assert_equal [ :unavailable ] * (passwords.size - 1), (results - winners).map(&:last)

    @editor.reload
    assert @editor.authenticate(winners.first.first)
    assert_equal 0, @editor.editor_sessions.count
    assert reset.reload.used?
  end
end
