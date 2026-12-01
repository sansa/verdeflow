class SealExperimentsArtifacts < ActiveRecord::Migration[8.1]
  def change
    change_table :experiments_artifacts, bulk: true do |t|
      t.references :attempt, null: true, foreign_key: { to_table: :experiments_attempts }
      t.bigint :expected_bytes, null: false
      t.string :expected_sha256, null: false, limit: 64
      t.bigint :byte_size
      t.string :sha256, limit: 64
      t.string :storage_key, null: false
      t.string :measurement_boundary
      t.string :state, null: false, default: "pending"
      t.datetime :sealed_at
      t.string :rejected_reason
    end

    add_index :experiments_artifacts, :storage_key, unique: true
    add_check_constraint :experiments_artifacts, "expected_bytes > 0", name: "artifacts_expected_bytes_positive"
    add_check_constraint :experiments_artifacts, "expected_sha256 ~ '^[0-9a-f]{64}$'", name: "artifacts_expected_digest_sha256"
    add_check_constraint :experiments_artifacts, "sha256 IS NULL OR sha256 ~ '^[0-9a-f]{64}$'", name: "artifacts_digest_sha256"
    add_check_constraint :experiments_artifacts, "state IN ('pending', 'sealed', 'rejected')", name: "artifacts_state_valid"
    add_check_constraint :experiments_artifacts, "(state = 'sealed') = (sealed_at IS NOT NULL)", name: "artifacts_sealed_timestamp"
  end
end
