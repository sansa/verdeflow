class AddProjectToExperimentsPlans < ActiveRecord::Migration[8.1]
  def change
    # Existing pre-project plans remain inaccessible until explicitly assigned.
    add_reference :experiments_plans, :project, null: true, foreign_key: true
  end
end
