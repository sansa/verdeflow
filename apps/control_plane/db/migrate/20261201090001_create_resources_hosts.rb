class CreateResourcesHosts < ActiveRecord::Migration[8.1]
  def change
    create_table :resources_hosts do |t|
      t.string :resource_id, null: false
      t.string :role, null: false
      t.jsonb :capabilities, null: false, default: {}
      t.string :state, null: false, default: "planned"

      t.timestamps
    end

    add_index :resources_hosts, :resource_id, unique: true
    add_check_constraint :resources_hosts, "resource_id ~ '^reg:host/[A-Za-z0-9_-]+$'", name: "resources_hosts_resource_id_format"
    add_check_constraint :resources_hosts, "role IN ('target', 'load_generator', 'collector', 'control', 'other')", name: "resources_hosts_role_valid"
    add_check_constraint :resources_hosts, "state IN ('planned', 'commissioning', 'available', 'maintenance', 'quarantined', 'retired')", name: "resources_hosts_state_valid"
    add_check_constraint :resources_hosts, "jsonb_typeof(capabilities) = 'object'", name: "resources_hosts_capabilities_object"
  end
end
