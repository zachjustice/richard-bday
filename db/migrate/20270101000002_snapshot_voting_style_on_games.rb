class SnapshotVotingStyleOnGames < ActiveRecord::Migration[8.1]
  def up
    add_column :games, :voting_style, :string
    execute <<~SQL
      UPDATE games
      SET voting_style = (SELECT voting_style FROM rooms WHERE rooms.id = games.room_id)
    SQL
    change_column_null :games, :voting_style, false
  end

  def down
    remove_column :games, :voting_style
  end
end
