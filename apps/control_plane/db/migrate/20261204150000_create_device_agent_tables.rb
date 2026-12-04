# Always-on device agents (#35, first slice): a host enrolled with a revocable
# device token runs `vf-agent --daemon`, which sends heartbeats and picks up the
# participant roles assigned to it. Only token digests are stored.
class CreateDeviceAgentTables < ActiveRecord::Migration[8.1]
  def change
    create_table :resources_host_tokens do |t|
      t.references :host, null: false, foreign_key: { to_table: :resources_hosts }
      t.uuid :public_id, null: false
      t.string :name, null: false
      t.string :token_digest, null: false
      t.bigint :created_by_id
      t.datetime :last_used_at
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :resources_host_tokens, :public_id, unique: true
    add_index :resources_host_tokens, :token_digest, unique: true
    add_check_constraint :resources_host_tokens, "token_digest ~ '^[0-9a-f]{64}$'", name: "resources_host_tokens_digest_format"

    add_column :resources_hosts, :agent_last_seen_at, :datetime
    add_column :resources_hosts, :agent_info, :jsonb, null: false, default: {}
    add_check_constraint :resources_hosts, "jsonb_typeof(agent_info) = 'object'", name: "resources_hosts_agent_info_object"
    # The host's inventory as its agent last reported it (OS, kernel, CPU, RAM,
    # board, firmware, detected measurement sources), kept for research
    # provenance; refresh_requested_at asks the agent to report it again.
    add_column :resources_hosts, :inventory, :jsonb, null: false, default: {}
    add_column :resources_hosts, :inventory_at, :datetime
    add_column :resources_hosts, :inventory_requested_at, :datetime
    add_check_constraint :resources_hosts, "jsonb_typeof(inventory) = 'object'", name: "resources_hosts_inventory_object"

    # A participant role waiting for its device agent to claim it. The grant is
    # issued when the agent claims the assignment, so no secret is stored.
    create_table :resources_agent_assignments do |t|
      t.references :host, null: false, foreign_key: { to_table: :resources_hosts }
      t.references :lease, null: false, foreign_key: { to_table: :resources_leases }
      t.string :attempt_ref, null: false
      t.string :role, null: false
      t.jsonb :resource_refs, null: false, default: []
      t.float :ready_timeout_s, null: false
      t.string :state, null: false, default: "pending"
      t.datetime :claimed_at
      t.timestamps
    end
    add_index :resources_agent_assignments, [ :host_id, :state ]
    add_index :resources_agent_assignments, [ :attempt_ref, :role ], unique: true
    add_check_constraint :resources_agent_assignments, "state IN ('pending', 'claimed', 'expired')",
      name: "resources_agent_assignments_state_valid"
    add_check_constraint :resources_agent_assignments, "role IN ('target', 'collector', 'load_generator')",
      name: "resources_agent_assignments_role_valid"
  end
end
