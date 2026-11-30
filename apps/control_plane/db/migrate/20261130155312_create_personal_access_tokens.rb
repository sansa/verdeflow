class CreatePersonalAccessTokens < ActiveRecord::Migration[8.1]
  def change
    create_table :personal_access_tokens do |t|
      t.references :user, null: false, foreign_key: true
      t.references :project, null: false, foreign_key: true
      t.string :name, null: false
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }
      t.string :token_digest, null: false, limit: 64
      t.jsonb :scopes, null: false, default: []
      t.datetime :expires_at, null: false
      t.datetime :revoked_at
      t.datetime :last_used_at

      t.timestamps
    end
    add_index :personal_access_tokens, :public_id, unique: true
    add_check_constraint :personal_access_tokens, "token_digest ~ '^[0-9a-f]{64}$'", name: "personal_tokens_digest_valid"
    add_check_constraint :personal_access_tokens, "jsonb_typeof(scopes) = 'array'", name: "personal_tokens_scopes_array"
    add_check_constraint :personal_access_tokens, "length(btrim(name)) > 0", name: "personal_tokens_name_present"
  end
end
