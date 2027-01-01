class AddRevisionToAnswers < ActiveRecord::Migration[8.1]
  def change
    add_column :answers, :revision, :integer, default: 0, null: false
  end
end
