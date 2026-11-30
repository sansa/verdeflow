class CreateExperimentsAttempts < ActiveRecord::Migration[8.1]
  def change
    create_table :experiments_attempts do |t|
      t.references :run, null: false, foreign_key: { to_table: :experiments_runs }
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }
      t.integer :sequence, null: false
      t.string :state, null: false, default: "pending"
      t.integer :lock_version, null: false, default: 0
      t.datetime :started_at
      t.datetime :finished_at

      t.timestamps
    end

    add_index :experiments_attempts, :public_id, unique: true
    add_index :experiments_attempts, [ :run_id, :sequence ], unique: true
    add_check_constraint :experiments_attempts, "sequence > 0", name: "attempts_sequence_positive"
    add_check_constraint :experiments_attempts, "state IN ('pending', 'running', 'succeeded', 'failed', 'cancelled')", name: "attempts_state_valid"
    add_check_constraint :experiments_attempts, "finished_at IS NULL OR started_at IS NULL OR finished_at >= started_at",
      name: "attempts_time_order"
  end
end
