class AddCreatedByToExperimentsPlans < ActiveRecord::Migration[8.1]
  # The plan's creator. A researcher may change only plans they created;
  # plans created before this column have no creator and are maintainer-only.
  def change
    add_reference :experiments_plans, :created_by, null: true, foreign_key: { to_table: :users }
  end
end
