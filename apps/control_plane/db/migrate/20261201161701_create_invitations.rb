class CreateInvitations < ActiveRecord::Migration[8.1]
  def change
    create_table :invitations do |t|
      t.references :project, null: false, foreign_key: true
      t.references :invited_by, null: false, foreign_key: { to_table: :users }
      t.references :accepted_by, null: true, foreign_key: { to_table: :users }
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }
      t.string :email_address, null: false
      t.string :role, null: false
      # Only a SHA-256 of the invitation secret is stored; the secret is shown once.
      t.string :token_digest, null: false, limit: 64
      t.datetime :expires_at, null: false
      t.datetime :accepted_at
      t.datetime :revoked_at

      t.timestamps
    end

    add_index :invitations, :public_id, unique: true
    add_index :invitations, :token_digest, unique: true
    # At most one open (neither accepted nor revoked) invitation per project and email.
    add_index :invitations, [ :project_id, :email_address ], unique: true,
      where: "accepted_at IS NULL AND revoked_at IS NULL", name: "index_invitations_open_per_project_email"
    add_check_constraint :invitations, "role IN ('viewer', 'researcher', 'project_maintainer')", name: "invitations_role_valid"
    add_check_constraint :invitations, "token_digest ~ '^[0-9a-f]{64}$'", name: "invitations_digest_sha256"
    add_check_constraint :invitations, "NOT (accepted_at IS NOT NULL AND revoked_at IS NOT NULL)", name: "invitations_single_outcome"
  end
end
