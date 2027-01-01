require "test_helper"
require_relative "../../db/migrate/20270101000002_add_voting_style_to_games"

class VotingStyleMigrationDatabase < ActiveRecord::Base
  self.abstract_class = true
end

class AddVotingStyleToGamesTest < ActiveSupport::TestCase
  test "backfills games from their own player votes after a room changes style" do
    database = VotingStyleMigrationDatabase
    database.establish_connection(adapter: "sqlite3", database: ":memory:")
    connection = database.connection
    connection.execute("CREATE TABLE rooms (id integer PRIMARY KEY, voting_style varchar)")
    connection.execute("CREATE TABLE games (id integer PRIMARY KEY, room_id integer)")
    connection.execute("CREATE TABLE votes (id integer PRIMARY KEY, game_id integer, vote_type varchar, rank integer)")
    connection.execute("INSERT INTO rooms (id, voting_style) VALUES (1, 'vote_once'), (2, 'ranked_top_3')")
    connection.execute("INSERT INTO games (id, room_id) VALUES (1, 1), (2, 1), (3, 2), (4, 2)")
    connection.execute("INSERT INTO votes (game_id, vote_type, rank) VALUES (1, 'player', 1), (1, 'audience', NULL), (2, 'player', NULL), (3, 'player', NULL), (4, 'audience', NULL)")

    migration = AddVotingStyleToGames.new
    migration.define_singleton_method(:connection) { connection }
    ActiveRecord::Migration.suppress_messages { migration.migrate(:up) }

    assert_equal [ [ 1, "ranked_top_3" ], [ 2, "vote_once" ], [ 3, "vote_once" ], [ 4, "ranked_top_3" ] ],
      connection.select_rows("SELECT id, voting_style FROM games ORDER BY id")
  ensure
    database&.connection_pool&.disconnect!
  end
end
