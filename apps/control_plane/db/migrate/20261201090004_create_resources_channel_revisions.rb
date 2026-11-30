class CreateResourcesChannelRevisions < ActiveRecord::Migration[8.1]
  def change
    create_table :resources_channel_revisions do |t|
      t.references :channel, null: false, foreign_key: { to_table: :resources_channels }
      t.integer :version, null: false
      t.jsonb :capability, null: false
      t.datetime :recorded_at, null: false

      t.timestamps
    end

    add_index :resources_channel_revisions, [ :channel_id, :version ], unique: true
    add_check_constraint :resources_channel_revisions, "version > 0", name: "resources_channel_revisions_version_positive"
    add_check_constraint :resources_channel_revisions, "jsonb_typeof(capability) = 'object'", name: "resources_channel_revisions_capability_object"
  end
end
