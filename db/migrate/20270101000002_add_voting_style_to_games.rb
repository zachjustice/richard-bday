# Each game keeps the voting style it started with, so credits and results for
# earlier games do not change when the room picks a different style later.
class AddVotingStyleToGames < ActiveRecord::Migration[8.1]
  def up
    add_column :games, :voting_style, :string

    # Player vote ranks preserve the style used by games that have votes.
    # For games without player votes, the room's current style is the only clue.
    execute <<~SQL
      UPDATE games
      SET voting_style = CASE
        WHEN EXISTS (
          SELECT 1 FROM votes
          WHERE votes.game_id = games.id AND votes.vote_type = 'player' AND votes.rank IS NOT NULL
        ) THEN 'ranked_top_3'
        WHEN EXISTS (
          SELECT 1 FROM votes
          WHERE votes.game_id = games.id AND votes.vote_type = 'player'
        ) THEN 'vote_once'
        ELSE COALESCE(
          (SELECT rooms.voting_style FROM rooms WHERE rooms.id = games.room_id),
          'vote_once'
        )
      END
    SQL

    change_column_null :games, :voting_style, false
  end

  def down
    remove_column :games, :voting_style
  end
end
