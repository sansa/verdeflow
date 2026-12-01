class CreateExperimentsParticipantEvents < ActiveRecord::Migration[8.1]
  # Every accepted participant report for an attempt (cross-host coordination,
  # #13/#36): who reported what, when it happened on the participant's own clock
  # (source_utc), and when the control plane received it. The measured window and
  # each host's clock relation are derived from these rows.
  def change
    create_table :experiments_participant_events do |t|
      t.references :attempt, null: false, foreign_key: { to_table: :experiments_attempts }
      t.string :role, null: false
      t.string :machine_identity, null: false
      t.string :operation, null: false
      t.string :command_id
      t.datetime :source_utc, precision: 6
      t.datetime :received_at, precision: 6, null: false
      t.float :rtt_s
      t.jsonb :payload, null: false, default: {}

      t.timestamps
    end

    add_index :experiments_participant_events, [ :attempt_id, :role, :command_id ], unique: true,
      where: "command_id IS NOT NULL", name: "index_participant_events_on_command"
    add_index :experiments_participant_events, [ :attempt_id, :received_at ]
    add_check_constraint :experiments_participant_events, "role IN ('target', 'collector', 'load_generator', 'control')",
      name: "participant_events_role_valid"
    add_check_constraint :experiments_participant_events, "rtt_s IS NULL OR rtt_s >= 0", name: "participant_events_rtt_nonnegative"
  end
end
