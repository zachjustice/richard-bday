class AddStateToEditorInvitations < ActiveRecord::Migration[8.1]
  def change
    add_column :editor_invitations, :state, :string, default: "pending", null: false
    add_check_constraint :editor_invitations, "state IN ('sending', 'pending', 'superseded', 'accepted')", name: "editor_invitation_state"

    reversible do |direction|
      direction.up do
        execute "UPDATE editor_invitations SET state = 'accepted' WHERE accepted_at IS NOT NULL"
      end
    end
  end
end
