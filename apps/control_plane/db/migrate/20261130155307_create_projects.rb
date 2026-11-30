class CreateProjects < ActiveRecord::Migration[8.1]
  def change
    create_table :projects do |t|
      t.string :name, null: false
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }

      t.timestamps
    end
    add_index :projects, :public_id, unique: true
    add_check_constraint :projects, "length(btrim(name)) > 0", name: "projects_name_present"
  end
end
