class AddPhaseVersionToRooms < ActiveRecord::Migration[8.1]
  def change
    add_column :rooms, :phase_version, :integer, default: 0, null: false
  end
end
