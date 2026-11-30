class AllowQuarantinedReservations < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :resources_reservations, name: "resources_reservations_state_valid"
    add_check_constraint :resources_reservations, "state IN ('active', 'released', 'quarantined')",
      name: "resources_reservations_state_valid"
  end

  def down
    remove_check_constraint :resources_reservations, name: "resources_reservations_state_valid"
    add_check_constraint :resources_reservations, "state IN ('active', 'released')",
      name: "resources_reservations_state_valid"
  end
end
