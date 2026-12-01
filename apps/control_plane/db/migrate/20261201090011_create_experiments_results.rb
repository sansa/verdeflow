class CreateExperimentsResults < ActiveRecord::Migration[8.1]
  def change
    create_table :experiments_results do |t|
      t.references :run, null: false, foreign_key: { to_table: :experiments_runs }
      t.references :attempt, null: false, foreign_key: { to_table: :experiments_attempts }
      t.references :artifact, null: true, foreign_key: { to_table: :experiments_artifacts }
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }
      t.string :measurement_outcome, null: false
      t.string :measurement_class, null: false
      t.string :observable
      t.string :boundary
      t.float :gross_energy_j
      t.string :analysis_method, null: false
      t.string :analysis_version, null: false
      t.string :content_sha256, null: false, limit: 64
      t.jsonb :document, null: false

      t.timestamps
    end

    add_index :experiments_results, :public_id, unique: true
    # One result per analysis version per attempt. A new version is a new row; an
    # existing version is never overwritten.
    add_index :experiments_results, [ :attempt_id, :analysis_method, :analysis_version ], unique: true,
      name: "index_results_on_attempt_and_analysis_version"
    add_check_constraint :experiments_results, "measurement_outcome IN ('valid', 'partial', 'failed')", name: "results_outcome_valid"
    add_check_constraint :experiments_results, "measurement_class IN ('hardware_measured', 'software_estimated', 'simulated', 'imported')", name: "results_class_valid"
    add_check_constraint :experiments_results, "content_sha256 ~ '^[0-9a-f]{64}$'", name: "results_digest_sha256"
    add_check_constraint :experiments_results, "jsonb_typeof(document) = 'object'", name: "results_document_object"
    add_check_constraint :experiments_results, "(measurement_outcome = 'failed') = (gross_energy_j IS NULL)", name: "results_failed_has_no_energy"
  end
end
