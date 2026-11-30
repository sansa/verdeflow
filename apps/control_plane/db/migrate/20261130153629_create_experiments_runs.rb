class CreateExperimentsRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :experiments_runs do |t|
      t.references :manifest, null: false, foreign_key: { to_table: :experiments_manifests }
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }
      t.integer :repetition_index, null: false
      t.string :state, null: false, default: "pending"
      t.integer :lock_version, null: false, default: 0

      t.timestamps
    end

    add_index :experiments_runs, :public_id, unique: true
    add_index :experiments_runs, [ :manifest_id, :repetition_index ], unique: true,
      name: "index_experiments_runs_on_manifest_and_repetition"
    add_check_constraint :experiments_runs, "repetition_index > 0", name: "runs_repetition_positive"
    add_check_constraint :experiments_runs, "state IN ('pending', 'active', 'finished', 'failed', 'cancelled')", name: "runs_state_valid"
  end
end
