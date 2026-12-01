class AddConnectionToResourcesInstruments < ActiveRecord::Migration[8.1]
  # How the acquisition host reaches a commissioned instrument (e.g. an INA260's
  # I2C bus and address). A commissioning fact, never set by a manifest.
  def change
    add_column :resources_instruments, :connection, :jsonb, null: false, default: {}
    add_check_constraint :resources_instruments, "jsonb_typeof(connection) = 'object'", name: "resources_instruments_connection_object"
  end
end
