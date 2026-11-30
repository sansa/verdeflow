class CreateResourcesLeases < ActiveRecord::Migration[8.1]
  def change
    create_table :resources_leases do |t|
      t.references :reservation, null: false, foreign_key: { to_table: :resources_reservations }
      t.integer :fencing_token, null: false
      t.string :state, null: false, default: "active"
      t.datetime :expires_at, null: false
      t.datetime :heartbeat_at
      t.string :recovery_outcome
      t.datetime :recovered_at

      t.timestamps
    end

    add_index :resources_leases, [ :reservation_id, :fencing_token ], unique: true
    add_check_constraint :resources_leases, "fencing_token > 0", name: "resources_leases_fencing_positive"
    add_check_constraint :resources_leases, "state IN ('active', 'expired', 'released')", name: "resources_leases_state_valid"
    add_check_constraint :resources_leases, "recovery_outcome IS NULL OR recovery_outcome IN ('released', 'quarantined')",
      name: "resources_leases_recovery_outcome_valid"
  end
end
