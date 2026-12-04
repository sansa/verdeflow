# Running the software under test from a project's container images (#65):
# registry logins (the token encrypted with Active Record encryption, keys in
# the environment's Rails credentials), the images a project uses, and the
# deployments a device agent carries out before a series' runs.
class CreateImagesAndDeployments < ActiveRecord::Migration[8.1]
  def change
    create_table :experiments_registry_credentials do |t|
      t.references :project, null: false, foreign_key: true
      t.uuid :public_id, null: false
      t.string :name, null: false
      t.string :registry, null: false # host, e.g. ghcr.io
      t.string :username, null: false
      t.text :token, null: false       # encrypted
      t.bigint :created_by_id
      t.datetime :last_used_at
      t.timestamps
    end
    add_index :experiments_registry_credentials, :public_id, unique: true
    add_index :experiments_registry_credentials, [ :project_id, :name ], unique: true

    create_table :experiments_container_images do |t|
      t.references :project, null: false, foreign_key: true
      t.references :registry_credential, foreign_key: { to_table: :experiments_registry_credentials }
      t.uuid :public_id, null: false
      t.string :name, null: false
      t.string :repository, null: false # e.g. ghcr.io/sansa/petclinic-rest
      t.text :description
      t.bigint :created_by_id
      t.timestamps
    end
    add_index :experiments_container_images, :public_id, unique: true
    add_index :experiments_container_images, [ :project_id, :repository ], unique: true

    create_table :experiments_deployments do |t|
      t.references :manifest, null: false, foreign_key: { to_table: :experiments_manifests }
      t.references :series, foreign_key: { to_table: :experiments_series }
      t.uuid :public_id, null: false
      t.string :machine_identity, null: false
      t.string :state, null: false, default: "pending"
      t.jsonb :spec, null: false, default: {}
      t.jsonb :report, null: false, default: {}
      t.text :error
      t.bigint :requested_by_id
      t.datetime :claimed_at
      t.datetime :finished_at
      t.timestamps
    end
    add_index :experiments_deployments, :public_id, unique: true
    add_index :experiments_deployments, [ :machine_identity, :state ]
    add_check_constraint :experiments_deployments, "state IN ('pending', 'deploying', 'ready', 'failed', 'expired')",
      name: "experiments_deployments_state_valid"
  end
end
