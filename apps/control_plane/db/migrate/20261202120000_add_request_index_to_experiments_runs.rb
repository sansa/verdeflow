class AddRequestIndexToExperimentsRuns < ActiveRecord::Migration[8.1]
  # A per-request profile (#26) runs each request of an http_load mix on its own:
  # the run records which request (its index in the manifest's mix).
  def change
    add_column :experiments_runs, :request_index, :integer
    add_check_constraint :experiments_runs, "request_index IS NULL OR request_index >= 0", name: "runs_request_index_nonnegative"
  end
end
