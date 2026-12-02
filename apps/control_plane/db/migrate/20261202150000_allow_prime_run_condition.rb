class AllowPrimeRunCondition < ActiveRecord::Migration[8.1]
  # A series may start with a prime run (#26): unmeasured-for-comparison load
  # that warms a freshly started service before the first measured run.
  def change
    remove_check_constraint :experiments_runs, "condition IN ('load', 'baseline')", name: "runs_condition_valid"
    add_check_constraint :experiments_runs, "condition IN ('load', 'baseline', 'prime')", name: "runs_condition_valid"
  end
end
