# Each game keeps the voting style it started with, so credits and results for
# earlier games do not change when the room picks a different style later.
class AddVotingStyleToGames < ActiveRecord::Migration[8.1]
  def up
    add_column :games, :voting_style, :string

    # Best available record for existing games is the room's current style.
    execute <<~SQL
      UPDATE games
      SET voting_style = COALESCE(
        (SELECT rooms.voting_style FROM rooms WHERE rooms.id = games.room_id),
        'vote_once'
      )
    SQL

    change_column_null :games, :voting_style, false
  end

  def down
    remove_column :games, :voting_style
  end
end
