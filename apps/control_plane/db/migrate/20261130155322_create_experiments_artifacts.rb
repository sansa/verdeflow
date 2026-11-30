class CreateExperimentsArtifacts < ActiveRecord::Migration[8.1]
  def change
    create_table :experiments_artifacts do |t|
      t.references :run, null: false, foreign_key: { to_table: :experiments_runs }
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }
      t.string :kind, null: false

      t.timestamps
    end
    add_index :experiments_artifacts, :public_id, unique: true
  end
end
