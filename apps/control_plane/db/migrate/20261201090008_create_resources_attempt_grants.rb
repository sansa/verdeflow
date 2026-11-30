class CreateResourcesAttemptGrants < ActiveRecord::Migration[8.1]
  def change
    create_table :resources_attempt_grants do |t|
      t.references :lease, null: false, foreign_key: { to_table: :resources_leases }
      t.string :machine_identity, null: false
      t.string :role, null: false
      t.string :attempt_ref, null: false
      t.jsonb :resource_refs, null: false, default: []
      t.jsonb :operations, null: false, default: []
      t.string :token_digest, null: false
      t.datetime :expires_at, null: false
      t.string :state, null: false, default: "active"

      t.timestamps
    end

    add_index :resources_attempt_grants, :token_digest, unique: true
    add_check_constraint :resources_attempt_grants, "state IN ('active', 'revoked')", name: "resources_attempt_grants_state_valid"
    add_check_constraint :resources_attempt_grants, "role IN ('target', 'load_generator', 'collector', 'control')", name: "resources_attempt_grants_role_valid"
    add_check_constraint :resources_attempt_grants, "jsonb_typeof(resource_refs) = 'array'", name: "resources_attempt_grants_refs_array"
    add_check_constraint :resources_attempt_grants, "jsonb_typeof(operations) = 'array'", name: "resources_attempt_grants_operations_array"
  end
end
