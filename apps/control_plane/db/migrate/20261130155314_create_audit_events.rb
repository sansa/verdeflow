class CreateAuditEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :audit_events do |t|
      t.references :actor, null: true, foreign_key: { to_table: :users }
      t.references :project, null: true, foreign_key: true
      t.string :action, null: false
      t.string :outcome, null: false
      t.string :resource_type
      t.string :resource_id
      t.string :ip_address

      t.timestamps
    end
    add_check_constraint :audit_events, "outcome IN ('allowed', 'denied')", name: "audit_events_outcome_valid"
    add_index :audit_events, [ :project_id, :created_at ]
  end
end
