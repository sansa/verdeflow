class CreateExperimentsSeries < ActiveRecord::Migration[8.1]
  # A series runs a manifest's repetitions in order (#26): with an idle
  # baseline, each repetition is a loaded run paired with a baseline run (the
  # target running, no load), so net energy per request can be reported. Runs
  # record their series, position, condition, and the baseline they compare to.
  def change
    create_table :experiments_series do |t|
      t.references :manifest, null: false, foreign_key: { to_table: :experiments_manifests }
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }
      t.string :state, null: false, default: "pending"
      t.integer :repetitions, null: false
      t.boolean :baseline, null: false, default: false
      t.jsonb :plan, null: false, default: [] # [{position, condition, repetition}] in execution order
      t.integer :position, null: false, default: 0 # runs started so far
      t.bigint :created_by_id
      t.boolean :cancel_requested, null: false, default: false
      t.string :error
      t.datetime :started_at
      t.datetime :finished_at

      t.timestamps
    end
    add_index :experiments_series, :public_id, unique: true
    add_index :experiments_series, :manifest_id, unique: true, where: "state IN ('pending', 'running')",
      name: "index_series_one_active_per_manifest"
    add_check_constraint :experiments_series, "state IN ('pending', 'running', 'finished', 'failed', 'cancelled')",
      name: "series_state_valid"
    add_check_constraint :experiments_series, "repetitions > 0", name: "series_repetitions_positive"

    change_table :experiments_runs do |t|
      t.references :series, foreign_key: { to_table: :experiments_series }
      t.integer :series_position
      t.string :condition, null: false, default: "load"
      t.references :baseline_run, foreign_key: { to_table: :experiments_runs }
    end
    add_check_constraint :experiments_runs, "condition IN ('load', 'baseline')", name: "runs_condition_valid"
  end
end
