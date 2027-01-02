require "test_helper"
require "timeout"

class ConcurrentAvatarClaimTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  test "overlapping avatar claims refresh the loser after both pass validation" do
    room = rooms(:one)
    player = users(:one)
    rival = User.create!(name: "Avatar Rival", room: room, role: User::PLAYER)
    original_avatar = player.avatar
    contested = User.available_avatars(room.id).first
    sessions = [ player, rival ].to_h do |user|
      session = ActionDispatch::Integration::Session.new(Rails.application)
      session.post("/session/resume", params: { code: room.code, name: user.name })
      [ user.id, session ]
    end

    entered = Queue.new
    release = { player.id => Queue.new, rival.id => Queue.new }
    adapter = ActiveRecord::ConnectionAdapters::SQLite3Adapter
    original_begin = adapter.instance_method(:begin_db_transaction)
    # Deferred transactions let both connections validate before a write.
    adapter.define_method(:begin_db_transaction) { begin_deferred_transaction }
    original = ActiveRecord::Validations::UniquenessValidator.instance_method(:validate_each)
    ids = release.keys
    ActiveRecord::Validations::UniquenessValidator.define_method(:validate_each) do |record, attribute, value|
      original.bind_call(self, record, attribute, value)
      if attribute == :avatar && ids.include?(record.id) && value == contested
        entered << record.id
        release.fetch(record.id).pop
      end
    end

    threads = sessions.transform_values do |session|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          session.patch("/avatar", params: { avatar: contested }, as: :turbo_stream)
          session.response
        end
      end
    end

    begin
      assert_equal ids.sort, Timeout.timeout(10) { 2.times.map { entered.pop }.sort }
      release.fetch(rival.id) << true
      winner_response = Timeout.timeout(10) { threads.fetch(rival.id).value }
      assert_equal 200, winner_response.status
      assert_equal contested, rival.reload.avatar
    ensure
      release.each_value { |queue| queue << true }
      ActiveRecord::Validations::UniquenessValidator.define_method(:validate_each, original)
      adapter.define_method(:begin_db_transaction, original_begin)
    end

    loser_response = Timeout.timeout(10) { threads.fetch(player.id).value }
    assert_equal 200, loser_response.status
    assert_equal original_avatar, player.reload.avatar
    assert_equal 1, User.where(room: room, avatar: contested).count
    assert_includes loser_response.body, "just taken"
    picker = Nokogiri::HTML(loser_response.body).at_css("#avatar-picker")
    assert_includes JSON.parse(picker["data-avatar-carousel-taken-value"]), contested
    assert_equal original_avatar, picker["data-avatar-carousel-current-value"]
  end
end
