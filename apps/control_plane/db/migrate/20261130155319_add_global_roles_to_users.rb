class AddGlobalRolesToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :lab_operator, :boolean, null: false, default: false
    add_column :users, :system_admin, :boolean, null: false, default: false
  end
end
