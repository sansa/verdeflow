class CreateMailSettings < ActiveRecord::Migration[8.1]
  # Installation-wide outgoing mail settings, edited by system admins in the UI.
  # A single row; the SMTP password is encrypted with Active Record encryption.
  def change
    create_table :mail_settings do |t|
      t.boolean :singleton, null: false, default: true
      t.string :smtp_address, null: false
      t.integer :smtp_port, null: false, default: 587
      t.boolean :enable_starttls, null: false, default: true
      t.string :smtp_username
      t.text :smtp_password # Active Record encryption ciphertext (keys in credentials)
      t.string :smtp_authentication
      t.string :smtp_domain
      t.string :from_address, null: false
      t.references :updated_by, null: true, foreign_key: { to_table: :users }

      t.timestamps
    end

    add_index :mail_settings, :singleton, unique: true
    add_check_constraint :mail_settings, "singleton", name: "mail_settings_single_row"
    add_check_constraint :mail_settings, "smtp_port BETWEEN 1 AND 65535", name: "mail_settings_port_range"
    add_check_constraint :mail_settings, "smtp_authentication IS NULL OR smtp_authentication IN ('plain', 'login', 'cram_md5')",
      name: "mail_settings_authentication_valid"
  end
end
