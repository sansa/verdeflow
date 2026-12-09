class AddQueuedSeriesState < ActiveRecord::Migration[8.1]
  # A series can wait in a queue (#26) and start once no other series is active.
  # A manifest still has at most one series that is queued, pending or running.
  def change
    remove_check_constraint :experiments_series, "state IN ('pending', 'running', 'finished', 'failed', 'cancelled')",
      name: "series_state_valid"
    add_check_constraint :experiments_series, "state IN ('queued', 'pending', 'running', 'finished', 'failed', 'cancelled')",
      name: "series_state_valid"

    remove_index :experiments_series, :manifest_id, unique: true, where: "state IN ('pending', 'running')",
      name: "index_series_one_active_per_manifest"
    add_index :experiments_series, :manifest_id, unique: true, where: "state IN ('queued', 'pending', 'running')",
      name: "index_series_one_active_per_manifest"
  end
end
