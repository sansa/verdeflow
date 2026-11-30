class CreateExperimentsPlans < ActiveRecord::Migration[8.1]
  def change
    create_table :experiments_plans do |t|
      t.string :title, null: false
      t.uuid :public_id, null: false, default: -> { "gen_random_uuid()" }

      t.timestamps
    end

    add_index :experiments_plans, :public_id, unique: true
    add_check_constraint :experiments_plans, "length(btrim(title)) > 0", name: "plans_title_present"
  end
end
