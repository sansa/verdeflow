class CreateMemberships < ActiveRecord::Migration[8.1]
  def change
    create_table :memberships do |t|
      t.references :user, null: false, foreign_key: true
      t.references :project, null: false, foreign_key: true
      t.string :role, null: false

      t.timestamps
    end
    add_index :memberships, [ :user_id, :project_id ], unique: true
    add_check_constraint :memberships,
      "role IN ('viewer', 'researcher', 'project_maintainer', 'lab_operator')", name: "memberships_role_valid"
  end
end
