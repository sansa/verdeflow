class CreateResourcesInstruments < ActiveRecord::Migration[8.1]
  def change
    create_table :resources_instruments do |t|
      t.references :host, null: false, foreign_key: { to_table: :resources_hosts }
      t.string :resource_id, null: false
      t.string :model, null: false
      t.string :serial
      t.string :driver
      t.jsonb :calibration
      t.string :state, null: false, default: "planned"

      t.timestamps
    end

    add_index :resources_instruments, :resource_id, unique: true
    add_check_constraint :resources_instruments, "resource_id ~ '^reg:instrument/[A-Za-z0-9_-]+$'", name: "resources_instruments_resource_id_format"
    add_check_constraint :resources_instruments, "state IN ('planned', 'commissioning', 'available', 'maintenance', 'quarantined', 'retired')", name: "resources_instruments_state_valid"
  end
end
