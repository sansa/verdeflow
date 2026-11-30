class CreateResourcesChannels < ActiveRecord::Migration[8.1]
  def change
    create_table :resources_channels do |t|
      t.references :instrument, null: false, foreign_key: { to_table: :resources_instruments }
      t.string :resource_id, null: false
      t.jsonb :capability, null: false
      t.integer :version, null: false, default: 1
      t.string :state, null: false, default: "planned"

      t.timestamps
    end

    add_index :resources_channels, :resource_id, unique: true
    add_check_constraint :resources_channels, "resource_id ~ '^reg:channel/[A-Za-z0-9_-]+$'", name: "resources_channels_resource_id_format"
    add_check_constraint :resources_channels, "version > 0", name: "resources_channels_version_positive"
    add_check_constraint :resources_channels, "jsonb_typeof(capability) = 'object'", name: "resources_channels_capability_object"
    add_check_constraint :resources_channels, "state IN ('planned', 'commissioning', 'available', 'maintenance', 'quarantined', 'retired')", name: "resources_channels_state_valid"
  end
end
