class CreateResourcesReservations < ActiveRecord::Migration[8.1]
  def change
    create_table :resources_reservations do |t|
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }
      t.string :state, null: false, default: "active"
      t.string :held_by
      t.references :project, null: true, foreign_key: true

      t.timestamps
    end

    add_index :resources_reservations, :public_id, unique: true
    add_check_constraint :resources_reservations, "state IN ('active', 'released')", name: "resources_reservations_state_valid"
  end
end
