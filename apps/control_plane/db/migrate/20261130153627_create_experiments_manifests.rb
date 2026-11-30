class CreateExperimentsManifests < ActiveRecord::Migration[8.1]
  def up
    create_table :experiments_manifests do |t|
      t.references :plan, null: false, foreign_key: { to_table: :experiments_plans }
      t.integer :revision, null: false
      t.string :schema_version, null: false
      t.string :canonicalization, null: false, default: "RFC8785"
      t.jsonb :content, null: false
      t.string :content_sha256, null: false, limit: 64
      t.string :state, null: false, default: "draft"
      t.datetime :accepted_at

      t.timestamps
    end

    add_index :experiments_manifests, [ :plan_id, :revision ], unique: true
    add_check_constraint :experiments_manifests, "revision > 0", name: "manifests_revision_positive"
    add_check_constraint :experiments_manifests, "jsonb_typeof(content) = 'object'", name: "manifests_content_object"
    add_check_constraint :experiments_manifests, "content_sha256 ~ '^[0-9a-f]{64}$'", name: "manifests_digest_sha256"
    add_check_constraint :experiments_manifests, "canonicalization = 'RFC8785'", name: "manifests_canonicalization_valid"
    add_check_constraint :experiments_manifests, "state IN ('draft', 'accepted')", name: "manifests_state_valid"
    add_check_constraint :experiments_manifests, "(state = 'accepted') = (accepted_at IS NOT NULL)", name: "manifests_acceptance_timestamp"

    execute <<~SQL
      CREATE FUNCTION experiments_reject_accepted_manifest_mutation() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        IF OLD.state = 'accepted' THEN
          RAISE EXCEPTION 'accepted manifests are immutable';
        END IF;
        IF TG_OP = 'UPDATE' THEN
          RETURN NEW;
        END IF;
        RETURN OLD;
      END;
      $$;

      CREATE TRIGGER experiments_accepted_manifest_immutable
      BEFORE UPDATE OR DELETE ON experiments_manifests
      FOR EACH ROW EXECUTE FUNCTION experiments_reject_accepted_manifest_mutation();
    SQL
  end

  def down
    drop_table :experiments_manifests
    execute "DROP FUNCTION experiments_reject_accepted_manifest_mutation()"
  end
end
