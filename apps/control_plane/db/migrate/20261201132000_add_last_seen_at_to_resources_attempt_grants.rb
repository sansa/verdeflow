class AddLastSeenAtToResourcesAttemptGrants < ActiveRecord::Migration[8.1]
  def change
    add_column :resources_attempt_grants, :last_seen_at, :datetime
  end
end
